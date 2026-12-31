using System;
using System.IO;
using System.Collections.Generic;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.Linq;
using System.Security.Cryptography;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;

public sealed class DedupPlan:IDisposable {
    public readonly List<SweepItem> Items=new List<SweepItem>();
    internal readonly List<FileStream> anchors=new List<FileStream>();
    public void Dispose(){foreach(FileStream file in anchors)file.Dispose();anchors.Clear();}
}

public sealed class DedupScan:VolumeScan {
    public sealed class Copy {
        public string fileId=Guid.NewGuid().ToString("N"),name,path,drive,lastWrite,createdAt;
        internal long stamp,bytes;
        internal Group owner;
    }
    public sealed class Group {
        public string groupId=Guid.NewGuid().ToString("N"),sha256Short;
        public long sizeBytes,reclaimableBytes;
        public Copy[] files;
        internal string digest;
    }
    const int Block=64*1024;
    readonly long threshold;
    readonly DateTime cutoff=DateTime.UtcNow.AddMinutes(-30);
    ConcurrentBag<Copy> candidates=new ConcurrentBag<Copy>();
    readonly Dictionary<string,Copy> offered=new Dictionary<string,Copy>();
    readonly ParallelOptions parallel=new ParallelOptions{MaxDegreeOfParallelism=8};
    volatile string phase="collecting";
    long candidateFiles,quickCount,hashedFiles,savings;
    int groupCount;
    Group[] groups=new Group[0];
    public DedupScan(string[] roots,int minSizeMB){
        if(minSizeMB!=1&&minSizeMB!=10&&minSizeMB!=50&&minSizeMB!=100)throw new ArgumentException();
        threshold=minSizeMB*1024L*1024L;
        foreach(string root in roots.Distinct(SafetyGuard.IC)){
            if(!SafetyGuard.NoLinks(root)||!Directory.Exists(root)||SafetyGuard.DedupBlocked(root))throw new ArgumentException();
            Enqueue(root,null);
        }
        Start();
    }
    protected override void DirectoryFound(Folder job,DirectoryInfo dir){
        if(!SafetyGuard.DedupBlocked(dir.FullName))Enqueue(dir.FullName,null);
    }
    protected override void FileFound(Folder job,FileInfo file){
        if(file.Length<threshold||file.LastWriteTimeUtc>=cutoff||SafetyGuard.DedupBlocked(file.FullName))return;
        candidates.Add(new Copy{path=file.FullName,name=file.Name,drive=file.FullName.Substring(0,1),
            lastWrite=file.LastWriteTime.ToString("s"),createdAt=file.CreationTime.ToString("o"),
            bytes=file.Length,stamp=file.LastWriteTimeUtc.Ticks});
    }
    static string Hex(byte[] digest){return BitConverter.ToString(digest).Replace("-","").ToLowerInvariant();}
    static void ReadPart(Stream s,byte[] buffer,int offset,int remaining){
        while(remaining>0){
            int n=s.Read(buffer,offset,remaining);
            if(n==0)throw new EndOfStreamException();
            remaining-=n;offset+=n;
        }
    }
    static string QuickHash(FileStream s){
        int n=(int)Math.Min(8192L,s.Length);
        byte[] data=new byte[n+8];
        if(n<8192)ReadPart(s,data,0,n);
        else{
            ReadPart(s,data,0,4096);s.Seek(-4096,SeekOrigin.End);ReadPart(s,data,4096,4096);
        }
        BitConverter.GetBytes(s.Length).CopyTo(data,n);
        using(SHA256 sha=SHA256.Create())return Hex(sha.ComputeHash(data));
    }
    string FullHash(FileStream stream){
        using(SHA256 sha=SHA256.Create()){
            byte[] buffer=new byte[Block];int n;
            while((n=stream.Read(buffer,0,buffer.Length))!=0){
                if(canceled)throw new OperationCanceledException();
                sha.TransformBlock(buffer,0,n,buffer,0);
            }
            sha.TransformFinalBlock(buffer,0,0);return Hex(sha.Hash);
        }
    }
    static bool Unchanged(Copy file){
        try{
            if(!SafetyGuard.ValidateTarget(file.path,"dedup"))return false;
            FileInfo f=new FileInfo(file.path);
            return f.Exists&&SafetyGuard.Plain(f)&&f.Length==file.bytes&&f.LastWriteTimeUtc.Ticks==file.stamp&&
                f.LastWriteTimeUtc<DateTime.UtcNow.AddMinutes(-30);
        }catch{return false;}
    }
    static FileStream Open(Copy file,bool quick){
        if(!Unchanged(file))throw new IOException();
        return new FileStream(file.path,FileMode.Open,FileAccess.Read,FileShare.Read,quick?4096:Block,
            quick?FileOptions.RandomAccess:FileOptions.SequentialScan);
    }
    ConcurrentDictionary<string,ConcurrentBag<Copy>> HashStage(IEnumerable<Copy> input,bool quick){
        ConcurrentDictionary<string,ConcurrentBag<Copy>> buckets=new ConcurrentDictionary<string,ConcurrentBag<Copy>>();
        Parallel.ForEach(input,parallel,delegate(Copy file,ParallelLoopState loop){
            if(canceled){loop.Stop();return;}
            current=file.path;
            try{
                string key;
                using(FileStream s=Open(file,quick)){
                    key=quick?QuickHash(s):FullHash(s);
                    if(s.Length!=file.bytes||!Unchanged(file))throw new IOException();
                }
                buckets.GetOrAdd(key,delegate(string ignored){return new ConcurrentBag<Copy>();}).Add(file);
                if(quick)Interlocked.Increment(ref quickCount);else Interlocked.Increment(ref hashedFiles);
            }catch(OperationCanceledException){loop.Stop();}
             catch(IOException){Interlocked.Increment(ref skipped);}
             catch(UnauthorizedAccessException){Interlocked.Increment(ref skipped);}
             catch(System.Security.SecurityException){Interlocked.Increment(ref skipped);}
        });
        return buckets;
    }
    protected override void Complete(){
        List<Copy> same=new List<Copy>();
        foreach(IGrouping<long,Copy> bucket in candidates.GroupBy(delegate(Copy c){return c.bytes;})){
            if(canceled)return;
            if(bucket.Count()>1)same.AddRange(bucket);
        }
        candidateFiles=same.Count;
        phase="quick_hash";
        var quick=HashStage(same,true);
        if(canceled)return;
        same.Clear();
        foreach(ConcurrentBag<Copy> bucket in quick.Values)if(bucket.Count>1)same.AddRange(bucket);
        phase="full_hash";
        var full=HashStage(same,false);
        if(canceled)return;
        List<Group> found=new List<Group>();
        foreach(var pair in full){
            if(pair.Value.Count<2)continue;
            HashSet<string> paths=new HashSet<string>(SafetyGuard.IC);
            Copy[] files=pair.Value.Where(delegate(Copy f){return paths.Add(f.path);}).OrderBy(delegate(Copy f){return f.path;}).ToArray();
            if(files.Length<2)continue;
            long bytes=files[0].bytes;
            Group group=new Group{digest=pair.Key,sha256Short=pair.Key.Substring(0,12),sizeBytes=bytes,files=files,
                reclaimableBytes=(files.Length-1)*bytes};
            found.Add(group);savings+=group.reclaimableBytes;
        }
        groupCount=found.Count;
        groups=found.OrderByDescending(delegate(Group g){return g.reclaimableBytes;}).Take(200).ToArray();
        foreach(Group g in groups)foreach(Copy file in g.files){file.owner=g;offered.Add(file.fileId,file);}
        phase="done";
    }
    protected override void ReleaseScratch(){
        // Only the displayed groups need to remain reachable after enumeration.
        candidates=null;
        if(canceled||error!=null){offered.Clear();groups=new Group[0];}
    }
    public string Status(){
        bool finished=!Running;
        Dictionary<string,object> data=new Dictionary<string,object>{
            {"state",finished?State:"running"},{"phase",phase},{"done",finished},{"scannedFiles",Interlocked.Read(ref count)},
            {"candidateFiles",Interlocked.Read(ref candidateFiles)},{"quickHashedFiles",Interlocked.Read(ref quickCount)},
            {"hashedFiles",Interlocked.Read(ref hashedFiles)},{"groupCount",groupCount},{"reclaimableBytes",Interlocked.Read(ref savings)},
            {"currentPath",current},{"skipped",Interlocked.Read(ref skipped)},{"error",error},{"elapsedMs",Elapsed}
        };
        if(finished)data["groups"]=canceled||error!=null?new Group[0]:groups;
        return LocalServer.Json(data);
    }
    public string Resolve(string id){
        Copy file;return !Running&&!canceled&&error==null&&offered.TryGetValue(id,out file)?file.path:null;
    }
    public DedupPlan Prepare(string[] ids){
        if(Running||canceled||error!=null||ids.Length==0)throw new ArgumentException();
        HashSet<string> selected=new HashSet<string>();
        Dictionary<string,List<Copy>> byGroup=new Dictionary<string,List<Copy>>();
        foreach(string id in ids){
            Copy copy;
            if(!selected.Add(id)||!offered.TryGetValue(id,out copy)||!Unchanged(copy))throw new ArgumentException();
            string key=copy.owner.groupId;
            if(!byGroup.ContainsKey(key))byGroup.Add(key,new List<Copy>());
            byGroup[key].Add(copy);
        }
        DedupPlan plan=new DedupPlan();
        try{
            // Validate every group before the first deletion. Pin a verified survivor against writes and deletion.
            foreach(List<Copy> remove in byGroup.Values){
                Group group=remove[0].owner;
                if(remove.Count>=group.files.Count(delegate(Copy f){return Unchanged(f);}))throw new ArgumentException();
                bool safe=false;
                foreach(Copy keep in group.files){
                    if(selected.Contains(keep.fileId))continue;
                    FileStream anchor=null;
                    try{
                        anchor=Open(keep,false);
                        if(FullHash(anchor)!=group.digest||!Unchanged(keep))continue;
                        plan.anchors.Add(anchor);anchor=null;safe=true;break;
                    }catch(IOException){}catch(UnauthorizedAccessException){}
                    finally{if(anchor!=null)anchor.Dispose();}
                }
                if(!safe)throw new ArgumentException();
                foreach(Copy f in remove)plan.Items.Add(new SweepItem{id=f.fileId,path=f.path,kind="dedup",
                    fileCount=1,sizeBytes=f.bytes,stamp=f.stamp,folder=false});
            }
            return plan;
        }catch{plan.Dispose();throw;}
    }
}
