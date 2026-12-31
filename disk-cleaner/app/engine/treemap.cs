using System;
using System.Collections.Generic;
using System.Collections.Concurrent;
using System.IO;
using System.Linq;
using System.Threading;
using System.Diagnostics;

// Each directory has a single writer. The last pending directory ends the enumeration.
public abstract class VolumeScan {
    protected sealed class Folder {
        public string Path;
        public object Tag;
    }
    readonly BlockingCollection<Folder> queue=new BlockingCollection<Folder>();
    readonly Stopwatch timer=Stopwatch.StartNew();
    int pending;
    protected long count,dirs,skipped;
    protected volatile string current="",error;
    protected volatile bool canceled;
    volatile bool done;
    public bool Running {get{return !done;}}
    protected string State {get{return !done?"running":canceled?"canceled":"done";}}
    protected long Elapsed {get{return timer.ElapsedMilliseconds;}}
    protected void Enqueue(string path,object tag){
        if(canceled)return;
        Interlocked.Increment(ref pending);
        queue.Add(new Folder{Path=path,Tag=tag});
    }
    protected void Start(){
        if(pending==0)throw new ArgumentException("没有可扫描的目录");
        Thread t=new Thread(new ThreadStart(Run));t.IsBackground=true;t.Start();
    }
    public void Cancel(){if(!done){canceled=true;queue.CompleteAdding();}}
    void Run(){
        try{
            Thread[] workers=new Thread[8];
            for(int k=0;k<workers.Length;k++){
                workers[k]=new Thread(new ThreadStart(Walk));workers[k].IsBackground=true;workers[k].Start();
            }
            foreach(Thread w in workers)w.Join();
            if(!canceled&&error==null)Complete();
        }catch{if(!canceled)error="扫描异常，请重新选择磁盘。";}
        finally{
            Folder unused;
            while(queue.TryTake(out unused)){}
            ReleaseScratch();
            timer.Stop();done=true;
        }
    }
    void Walk(){
        try{
            foreach(Folder job in queue.GetConsumingEnumerable()){
                if(canceled)return;
                current=job.Path;
                try{
                    if(!SafetyGuard.NoLinks(job.Path)){Interlocked.Increment(ref skipped);continue;}
                    Interlocked.Increment(ref dirs);
                    foreach(FileSystemInfo entry in new DirectoryInfo(job.Path).EnumerateFileSystemInfos()){
                        if(canceled)return;
                        try{
                            if(!SafetyGuard.Plain(entry)){Interlocked.Increment(ref skipped);continue;}
                            FileInfo f=entry as FileInfo;
                            if(f==null)DirectoryFound(job,(DirectoryInfo)entry);
                            else{Interlocked.Increment(ref count);FileFound(job,f);}
                        }catch(IOException){Interlocked.Increment(ref skipped);}
                         catch(UnauthorizedAccessException){Interlocked.Increment(ref skipped);}
                         catch(System.Security.SecurityException){Interlocked.Increment(ref skipped);}
                    }
                }catch(IOException){Interlocked.Increment(ref skipped);}
                 catch(UnauthorizedAccessException){Interlocked.Increment(ref skipped);}
                 catch(System.Security.SecurityException){Interlocked.Increment(ref skipped);}
                finally{if(Interlocked.Decrement(ref pending)==0)queue.CompleteAdding();}
            }
        }catch{if(!canceled){error="遍历中断，请重试。";queue.CompleteAdding();}}
    }
    protected abstract void DirectoryFound(Folder job,DirectoryInfo dir);
    protected abstract void FileFound(Folder job,FileInfo file);
    protected abstract void Complete();
    protected virtual void ReleaseScratch(){}
}

public sealed class TreeScan:VolumeScan {
    class Entry {
        internal string name,path,id;
        internal long bytes,files,folders;
        internal DateTime modified;
        internal Entry parent;
        internal List<Entry> children,top;
        internal int direct;
        internal bool IsDir {get{return children!=null;}}
        internal string Category {get{
            if(IsDir)return "dir";
            switch(Path.GetExtension(name).ToLowerInvariant()){
                case ".mp4":case ".mov":case ".mkv":case ".avi":case ".flv":case ".ts":return "video";
                case ".mp3":case ".wav":case ".flac":case ".ogg":case ".m4a":return "audio";
                case ".png":case ".jpg":case ".jpeg":case ".webp":case ".psd":case ".bmp":case ".gif":return "image";
                case ".zip":case ".7z":case ".rar":case ".tar":case ".gz":case ".iso":case ".wim":return "archive";
                case ".exe":case ".msi":case ".apk":case ".ipa":case ".dll":case ".pak":case ".ucas":case ".vpk":return "app";
                case ".pdf":case ".docx":case ".xlsx":case ".pptx":case ".md":case ".txt":case ".json":case ".cs":case ".js":case ".py":return "doc";
                default:return "other";
            }
        }}
    }
    readonly Entry root;
    readonly Dictionary<string,Entry> published=new Dictionary<string,Entry>();
    long total;
    public TreeScan(string path){
        if(!SafetyGuard.NoLinks(path)||!Directory.Exists(path))throw new ArgumentException();
        root=MakeDir(null,path);Publish(root);Enqueue(path,root);Start();
    }
    static Entry MakeDir(Entry parent,string path){
        return new Entry{parent=parent,path=path,name=parent==null?path:Path.GetFileName(path),
            children=new List<Entry>(),top=new List<Entry>()};
    }
    string Publish(Entry e){
        if(e.id==null){e.id=Guid.NewGuid().ToString("N");published.Add(e.id,e);}
        return e.id;
    }
    public string Resolve(string id){
        Entry e;return !Running&&!canceled&&error==null&&published.TryGetValue(id,out e)?e.path:null;
    }
    protected override void DirectoryFound(Folder job,DirectoryInfo dir){
        Entry p=(Entry)job.Tag,child=MakeDir(p,dir.FullName);
        p.direct++;p.children.Add(child);Enqueue(child.path,child);
    }
    static int Largest(Entry a,Entry b){
        int c=b.bytes.CompareTo(a.bytes);
        return c!=0?c:SafetyGuard.IC.Compare(a.path,b.path);
    }
    static void Keep(List<Entry> list,Entry value,int cap){
        if(list.Count==cap&&Largest(list[cap-1],value)<=0)return;
        int k=list.BinarySearch(value,bySize);
        list.Insert(k<0?~k:k,value);
        if(list.Count>cap)list.RemoveAt(cap);
    }
    static readonly IComparer<Entry> bySize=Comparer<Entry>.Create(Largest);
    protected override void FileFound(Folder job,FileInfo file){
        Entry p=(Entry)job.Tag;
        long bytes=file.Length;
        p.bytes+=bytes;p.files++;p.direct++;Interlocked.Add(ref total,bytes);
        // Only the 60 largest direct files can ever appear in a response.
        if(p.top.Count==60&&p.top[59].bytes>bytes)return;
        Keep(p.top,new Entry{name=file.Name,path=file.FullName,bytes=bytes,files=1,modified=file.LastWriteTimeUtc},60);
    }
    protected override void Complete(){Fold(root);}
    protected override void ReleaseScratch(){
        if(canceled||error!=null){
            root.children.Clear();root.top.Clear();published.Clear();
        }
    }
    void Fold(Entry p){
        List<Entry> visible=p.top;
        p.top=visible.Take(20).ToList();
        foreach(Entry d in p.children){
            if(canceled)return;
            Fold(d);
            p.bytes+=d.bytes;p.files+=d.files;p.folders+=1+d.folders;
            foreach(Entry file in d.top)Keep(p.top,file,20);
            Keep(visible,d,60);
        }
        p.children=visible;
    }
    public string Status(){
        bool finished=!Running;
        return LocalServer.Json(new {state=finished?State:"running",done=finished,fileCount=Interlocked.Read(ref count),
            dirCount=Interlocked.Read(ref dirs),currentDir=current,skipped=Interlocked.Read(ref skipped),error=error,
            rootId=finished&&!canceled&&error==null?root.id:null,totalBytes=Interlocked.Read(ref total),elapsedMs=Elapsed});
    }
    public string Node(string id){
        if(Resolve(id)==null||!published[id].IsDir)throw new ArgumentException();
        Entry p=published[id];
        List<object> crumbs=new List<object>(),children=new List<object>(),top=new List<object>();
        for(Entry n=p;n!=null;n=n.parent)crumbs.Add(new {nodeId=Publish(n),name=n.name});
        crumbs.Reverse();
        long rest=p.bytes,remaining=p.files;
        foreach(Entry child in p.children){
            rest-=child.bytes;remaining-=child.files;
            children.Add(new {nodeId=Publish(child),name=child.name,path=child.path,sizeBytes=child.bytes,
                fileCount=child.files,isDir=child.IsDir,category=child.Category});
        }
        if(p.direct>p.children.Count)children.Add(new {nodeId=(string)null,name="其他 "+(p.direct-p.children.Count)+" 项",
            sizeBytes=rest,fileCount=remaining,isDir=false,category="other",synthetic=true});
        foreach(Entry file in p.top)top.Add(new {viewId=Publish(file),name=file.name,path=file.path,sizeBytes=file.bytes,
            category=file.Category,lastWrite=file.modified.ToLocalTime().ToString("s")});
        return LocalServer.Json(new {node=new {nodeId=p.id,name=p.name,path=p.path,sizeBytes=p.bytes,fileCount=p.files,dirCount=p.folders},
            breadcrumbs=crumbs,children=children,topFiles=top});
    }
}
