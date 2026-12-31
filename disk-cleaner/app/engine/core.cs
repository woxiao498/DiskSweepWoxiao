using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using System.Collections.Generic;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.Threading;
using System.Threading.Tasks;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Web.Script.Serialization;
using Microsoft.VisualBasic.FileIO;

public static class SafetyGuard {
    public static readonly StringComparer IC = StringComparer.OrdinalIgnoreCase;
    public static string ToolRoot,Downloads;
    public static string TempPath {get{return Normal(Environment.GetEnvironmentVariable("TEMP")??Path.GetTempPath());}}
    public static string Normal(string p){return Path.GetFullPath(p).TrimEnd('\\');}
    public static bool Under(string p,string root){
        return !String.IsNullOrEmpty(root)&&p!=null&&(IC.Equals(p,root)||p.StartsWith(root.TrimEnd('\\')+"\\",StringComparison.OrdinalIgnoreCase));
    }
    static readonly Regex blacklist=new Regex(
        @"(?:^|\\)(?:nt_db|PSOCache|ShaderCache|Login Data(?: For Account)?|Cookies|Web Data|Bookmarks|Local State|System Volume Information|WindowsApps|Recovery|Projects)(?:$|[\\.\-])|"+
        @"\\(?:xwechat_files|WeChat Files)\\(?:[^\\]+\\)?(?:Backup|Msg|FileStorage\\(?:File|Image))(?:$|\\)", RegexOptions.IgnoreCase|RegexOptions.Compiled);
    public static bool Protected(string p){return blacklist.IsMatch(p);}
    public static bool Plain(FileSystemInfo f){
        try{return (f.Attributes&FileAttributes.ReparsePoint)==0;}catch{return false;}
    }
    public static bool NoLinks(string p){
        try{
            if(!Regex.IsMatch(p,@"^[a-zA-Z]:\\"))return false;
            string at=p.Substring(0,3);
            if(new DriveInfo(at).DriveType!=DriveType.Fixed)return false;
            foreach(string part in p.Substring(3).Split('\\')){
                if(part=="")continue;
                if(part=="."||part==".."||part.EndsWith(" ")||part.EndsWith(".")||part.Contains(":"))return false;
                at=Path.Combine(at,part);
                if((File.GetAttributes(at)&FileAttributes.ReparsePoint)!=0)return false;
            }
            return true;
        }catch{return false;}
    }
    static readonly Regex dedupFolders=new Regex(@"(?:^|\\)(?:Windows|Program Files(?: \(x86\))?|ProgramData|AppData|WindowsApps|System Volume Information|\$RECYCLE\.BIN|Recovery|node_modules|\.git|\.venv|steamapps\\common|WeGameApps|Epic Games|Riot Games)(?:\\|$)",RegexOptions.IgnoreCase|RegexOptions.Compiled);
    static readonly Regex dependencies=new Regex(@"\.(?:dll|sys|ocx|mui|so|pyd|pak|ucas|utoc|vpk|rpf|class|obj|pdb|lib|cat|inf|manifest)$",RegexOptions.IgnoreCase|RegexOptions.Compiled);
    public static bool DedupBlocked(string path){
        return Under(path,ToolRoot)||Protected(path)||dedupFolders.IsMatch(path)||dependencies.IsMatch(path);
    }
    public static bool ValidateTarget(string path,string kind){
        try{
            if(String.IsNullOrWhiteSpace(path)||!Regex.IsMatch(path,@"^[a-zA-Z]:\\")||path.Length<=3)return false;
            string p=Normal(path);
            if(p.Length<=3||!IC.Equals(p,path.TrimEnd('\\'))||Protected(p)||Under(ToolRoot,p)||Under(p,ToolRoot))return false;
            string[] a=p.Substring(3).Split('\\');
            if(IC.Equals(a[0],"Users")&&a.Length<=2)return false;
            if(Regex.IsMatch(a[a.Length-1],@"^(Desktop|Documents|Pictures|Videos|Downloads|AppData|Local|Roaming|Users|Program Files( \(x86\))?|ProgramData|Windows|Boot|PerfLogs)$",RegexOptions.IgnoreCase))return false;
            foreach(string s in new string[]{Downloads,Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory),Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments),Environment.GetFolderPath(Environment.SpecialFolder.MyPictures),Environment.GetFolderPath(Environment.SpecialFolder.MyVideos),Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData)})
                if(Under(s,p))return false;
            string win=Environment.GetEnvironmentVariable("SystemRoot");
            if((Under(p,win)||IC.Equals(a[0],"Windows"))&&!(kind=="temp"&&IC.Equals(p,win+@"\Temp")))return false;
            if(kind=="temp"&&!IC.Equals(p,TempPath))return false;
            if(kind=="dedup"&&(DedupBlocked(p)||!NoLinks(p)||!File.Exists(p)||File.GetLastWriteTimeUtc(p)>=DateTime.UtcNow.AddMinutes(-30)))return false;
            if(IC.Equals(a[0],"$RECYCLE.BIN")||kind=="recycle_bin")
                return kind=="recycle_bin"&&a.Length==2&&IC.Equals(a[0],"$RECYCLE.BIN")&&
                    IC.Equals(a[1],System.Security.Principal.WindowsIdentity.GetCurrent().User.Value)&&NoLinks(p);
            if(!NoLinks(p))return false;
            if(Directory.Exists(p)&&a.Length==1&&kind!="temp"&&!IC.Equals(a[0],"SquirrelTemp")&&
                !Regex.IsMatch(a[0],@"^(opt\d+|run\d+|stage-[a-z0-9]{6,}|backup-[0-9a-f]{8,}|(app-)?\d+(\.\d+){2,3}|node_modules|build|npm-cache|\.?pnpm-store)$",RegexOptions.IgnoreCase))return false;
            return true;
        }catch{return false;}
    }
}

public class SweepItem {
    public string id=Guid.NewGuid().ToString("N"),stage,risk,category,title,plainDesc,consequence,path,drive,lastWrite,activeReason;
    public string itemId {get{return id;}}
    public bool defaultChecked,forceDirect,activeLocked;
    public long sizeBytes,fileCount;
    public string[] evidence;
    public Dictionary<string,string> meta=new Dictionary<string,string>();
    [ScriptIgnore] public string kind,filter;
    [ScriptIgnore] public string[] except;
    [ScriptIgnore] public long stamp;
    [ScriptIgnore] public bool folder;
    [ScriptIgnore] internal Dictionary<string,long> tempFiles;
}
public class DriveView {
    public string drive,status;
    public long totalBytes,usedBytes,freeBytes;
    public double freePercent;
    public static DriveView[] All(){
        List<DriveView> data=new List<DriveView>();
        foreach(DriveInfo d in DriveInfo.GetDrives())try{
            if(d.DriveType!=DriveType.Fixed||!d.IsReady)continue;
            long total=d.TotalSize,free=d.AvailableFreeSpace;
            double pct=100.0*free/total;
            data.Add(new DriveView{drive=d.Name.Substring(0,1),totalBytes=total,freeBytes=free,usedBytes=total-free,
                freePercent=Math.Round(pct,2),status=pct<15?"critical":pct<25?"warning":"healthy"});
        }catch(IOException){}catch(UnauthorizedAccessException){}
        return data.ToArray();
    }
}
public class CleanResult {
    public string id,path,action,reason;
    public long deleted,skipped,bytes;
}
public static class SafeCleaner {
    class Batch {
        internal List<FileInfo> files=new List<FileInfo>();
        internal List<DirectoryInfo> dirs=new List<DirectoryInfo>();
        internal long size,skipped;
        internal DateTime last=DateTime.MinValue;
        internal bool active,incomplete,signature;
    }
    static bool Busy(string path){
        try{using(File.Open(path,FileMode.Open,FileAccess.Read,FileShare.None))return false;}catch{return true;}
    }
    static bool Special(SweepItem i){return i.kind=="temp"||i.kind=="recycle_bin"||!String.IsNullOrEmpty(i.filter);}
    static Batch Inspect(SweepItem i,bool cleaning){
        Batch b=new Batch();
        DateTime limit=DateTime.UtcNow.AddMinutes(-30);
        Regex filter=String.IsNullOrEmpty(i.filter)?null:new Regex(i.filter,RegexOptions.IgnoreCase);
        Stack<FileSystemInfo> todo=new Stack<FileSystemInfo>();
        if(i.folder)todo.Push(new DirectoryInfo(i.path));else todo.Push(new FileInfo(i.path));
        while(todo.Count!=0){
            FileSystemInfo f=todo.Pop();
            try{
                string p=f.FullName;
                if(!SafetyGuard.Plain(f)||SafetyGuard.Protected(p)||SafetyGuard.Under(p,SafetyGuard.ToolRoot)||
                    (i.except!=null&&Array.Exists(i.except,delegate(string x){return SafetyGuard.IC.Equals(x,p);}))){
                    b.incomplete=true;b.skipped++;continue;
                }
                DirectoryInfo dir=f as DirectoryInfo;
                if(dir!=null){
                    if(cleaning&&!SafetyGuard.NoLinks(p)){b.incomplete=true;b.skipped++;continue;}
                    // Capture directory age before our own file deletions update its timestamp.
                    if(!SafetyGuard.IC.Equals(p,i.path)&&(i.kind!="temp"||dir.LastWriteTimeUtc<limit))b.dirs.Add(dir);
                    foreach(FileSystemInfo child in dir.EnumerateFileSystemInfos()){
                        if(i.kind=="recycle_bin"&&p==i.path&&!Regex.IsMatch(child.Name,@"^\$[RI].+",RegexOptions.IgnoreCase))continue;
                        if(i.kind=="temp"&&child is DirectoryInfo&&Regex.IsMatch(child.Name,@"^(Disk Cache.*|playwright_(chromium|webkit|firefox)dev_profile-[a-z0-9]+)$",RegexOptions.IgnoreCase))continue;
                        todo.Push(child);
                    }
                    continue;
                }
                DateTime time=f.LastWriteTimeUtc;
                if(filter!=null&&!filter.IsMatch(f.Name)){
                    if(time>=limit)b.active=true;
                    continue;
                }
                if(i.folder&&time>=limit){
                    if(i.kind=="temp"){b.skipped++;continue;}
                    b.active=true;
                }
                if(i.kind=="temp"){
                    long tick;
                    if((cleaning&&(i.tempFiles==null||!i.tempFiles.TryGetValue(p,out tick)||tick!=time.Ticks))||Busy(p)){
                        b.skipped++;continue;
                    }
                }
                FileInfo file=(FileInfo)f;
                b.size+=file.Length;b.files.Add(file);
                if(time>b.last)b.last=time;
                if(SafetyGuard.IC.Equals(file.Extension,".aecache"))b.signature=true;
            }catch{b.incomplete=true;b.skipped++;}
        }
        return b;
    }
    static string[] TrashEvidence(Batch b){
        List<Tuple<long,string>> list=new List<Tuple<long,string>>();
        foreach(FileInfo f in b.files){
            if(!f.Name.StartsWith("$I",StringComparison.OrdinalIgnoreCase)||f.Length<26||f.Length>128*1024)continue;
            try{
                byte[] data=File.ReadAllBytes(f.FullName);
                int offset=BitConverter.ToInt64(data,0)==2?28:24;
                string original=Encoding.Unicode.GetString(data,offset,data.Length-offset).TrimEnd('\0');
                long bytes=BitConverter.ToInt64(data,8);
                list.Add(Tuple.Create(bytes,original+" · "+DeepScan.Size(bytes)));
            }catch{}
        }
        return list.OrderByDescending(delegate(Tuple<long,string> x){return x.Item1;}).Take(10).Select(delegate(Tuple<long,string> x){return x.Item2;}).ToArray();
    }
    public static SweepItem[] Measure(SweepItem[] plan){
        ConcurrentBag<SweepItem> result=new ConcurrentBag<SweepItem>();
        Parallel.ForEach(plan,new ParallelOptions{MaxDegreeOfParallelism=8},delegate(SweepItem i){
            if(!SafetyGuard.ValidateTarget(i.path,i.kind))return;
            i.folder=Directory.Exists(i.path);
            Batch b=Inspect(i,false);
            if(b.size<=0||(i.kind=="ae"&&!b.signature)||(i.kind=="profile"&&b.active))return;
            i.fileCount=b.files.Count;i.sizeBytes=b.size;i.stamp=b.last.Ticks;
            if(i.kind=="temp"){
                i.tempFiles=new Dictionary<string,long>(SafetyGuard.IC);
                foreach(FileInfo f in b.files)i.tempFiles[f.FullName]=f.LastWriteTimeUtc.Ticks;
                foreach(DirectoryInfo d in b.dirs)i.tempFiles[d.FullName+"\\"]=d.LastWriteTimeUtc.Ticks;
            }
            i.lastWrite=b.last.ToLocalTime().ToString("s");
            i.drive=i.path.Substring(0,1).ToUpperInvariant();
            i.activeLocked=b.active;
            if(b.active)i.activeReason="最近 30 分钟仍有文件写入，请稍后重新体检。";
            if(i.kind=="recycle_bin")i.evidence=TrashEvidence(b);
            i.defaultChecked=i.risk=="safe"&&!i.activeLocked;
            i.forceDirect=i.forceDirect||i.fileCount>2000;
            i.meta["kind"]=i.kind;
            result.Add(i);
        });
        return result.OrderBy(delegate(SweepItem i){return i.path;}).ToArray();
    }
    static CleanResult Refuse(CleanResult r,SweepItem item,string why){
        r.reason=why;r.skipped=Math.Max(1,item.fileCount);return r;
    }
    public static CleanResult Clean(SweepItem i,string mode){
        CleanResult r=new CleanResult{id=i.id,path=i.path,action=mode=="recycle"&&!i.forceDirect?"recycle":"permanent"};
        if((mode!="recycle"&&mode!="permanent")||i.activeLocked||!SafetyGuard.ValidateTarget(i.path,i.kind)||i.folder!=Directory.Exists(i.path))
            return Refuse(r,i,"受保护、已锁定或路径已改变");
        Batch b=Inspect(i,true);
        if(i.kind=="dedup"&&!SafetyGuard.ValidateTarget(i.path,"dedup"))return Refuse(r,i,"文件已变化或受保护");
        if(b.active)return Refuse(r,i,"最近 30 分钟内有写入");
        if(i.kind!="temp"&&(b.size!=i.sizeBytes||b.files.Count!=i.fileCount||b.last.Ticks!=i.stamp))
            return Refuse(r,i,"扫描后内容已变化，请重新扫描");
        r.skipped=b.skipped;
        if(r.action=="recycle"){
            if(i.kind=="temp"||i.kind=="recycle_bin"||!SafetyGuard.NoLinks(i.path)||b.files.Count>2000)return Refuse(r,i,"存在链接、受保护内容或读取不完整，已跳过");
            if(!String.IsNullOrEmpty(i.filter)){
                // Filtered update directories can hold application state. Send only matched files.
                foreach(FileInfo f in b.files){
                    try{
                        if(!SafetyGuard.NoLinks(f.FullName)||File.GetLastWriteTimeUtc(f.FullName)>=DateTime.UtcNow.AddMinutes(-30)){
                            r.skipped++;continue;
                        }
                        long bytes=f.Length;
                        Microsoft.VisualBasic.FileIO.FileSystem.DeleteFile(f.FullName,UIOption.OnlyErrorDialogs,RecycleOption.SendToRecycleBin,UICancelOption.ThrowException);
                        r.deleted++;r.bytes+=bytes;
                    }catch{r.skipped++;}
                }
                if(r.skipped>0)r.reason="部分文件被占用、受保护或回收失败";
                return r;
            }
            if(b.incomplete)return Refuse(r,i,"目录含链接、受保护内容或读取不完整");
            try{
                if(i.folder)Microsoft.VisualBasic.FileIO.FileSystem.DeleteDirectory(i.path,UIOption.OnlyErrorDialogs,RecycleOption.SendToRecycleBin,UICancelOption.ThrowException);
                else Microsoft.VisualBasic.FileIO.FileSystem.DeleteFile(i.path,UIOption.OnlyErrorDialogs,RecycleOption.SendToRecycleBin,UICancelOption.ThrowException);
                r.deleted=b.files.Count;r.bytes=b.size;
            }catch{return Refuse(r,i,"回收失败或已取消，未切换为直清");}
            return r;
        }
        List<FileInfo> info=new List<FileInfo>();
        foreach(FileInfo f in b.files){
            // Keep the original-name record until its corresponding recycled payload is gone.
            if(i.kind=="recycle_bin"&&SafetyGuard.IC.Equals(f.DirectoryName,i.path)&&f.Name.StartsWith("$I",StringComparison.OrdinalIgnoreCase)){
                info.Add(f);continue;
            }
            try{
                if(!SafetyGuard.NoLinks(f.FullName)||SafetyGuard.Protected(f.FullName)||(i.folder&&File.GetLastWriteTimeUtc(f.FullName)>=DateTime.UtcNow.AddMinutes(-30))){r.skipped++;continue;}
                long n=f.Length;
                File.Delete(f.FullName);r.deleted++;r.bytes+=n;
            }catch{r.skipped++;}
        }
        for(int k=b.dirs.Count-1;k>=0;k--){
            DirectoryInfo d=b.dirs[k];
            if(!String.IsNullOrEmpty(i.filter))continue;
            long stamp;
            if(i.kind=="temp"&&(i.tempFiles==null||!i.tempFiles.TryGetValue(d.FullName+"\\",out stamp)||stamp!=d.LastWriteTimeUtc.Ticks))continue;
            try{if(SafetyGuard.NoLinks(d.FullName))Directory.Delete(d.FullName,false);}catch{}
        }
        foreach(FileInfo f in info){
            try{
                string payload=Path.Combine(i.path,"$R"+f.Name.Substring(2));
                if(b.incomplete||!SafetyGuard.NoLinks(f.FullName)||File.Exists(payload)||Directory.Exists(payload)||File.GetLastWriteTimeUtc(f.FullName)!=f.LastWriteTimeUtc){
                    r.skipped++;continue;
                }
                long bytes=f.Length;
                File.Delete(f.FullName);r.deleted++;r.bytes+=bytes;
            }catch{r.skipped++;}
        }
        if(i.folder&&!Special(i))try{if(SafetyGuard.NoLinks(i.path))Directory.Delete(i.path,false);}catch{}
        if(r.skipped>0)r.reason="活跃、受保护、占用或无权访问的文件已跳过";
        return r;
    }
}

public class TopDir {
    public string path,viewId=Guid.NewGuid().ToString("N");
    public long sizeBytes;
    public int depth;
}
public sealed class DeepScan {
    const long MB=1024*1024;
    const RegexOptions Opt=RegexOptions.IgnoreCase|RegexOptions.Compiled;
    static readonly Regex VersionName=new Regex(@"^(app-)?\d+\.\d+(\.\d+){1,2}$",Opt);
    static readonly Regex Iteration=new Regex(@"^(?:(opt)\d+|(run)\d+|(stage-)[a-z0-9]{6,}$|(backup-)[0-9a-f]{8,}$)",Opt);
    static readonly Regex Cache=new Regex(@"\\(?:\.?pnpm(?:\\(?:store|cache)|-store)|npm-cache|(?:pip|uv|yarn)\\cache|\.gradle\\caches)$",Opt);
    static readonly Regex Runtime=new Regex(@"\\(?:app\.asar\.unpacked|resources|Program Files(?: \(x86\))?|WindowsApps|node_modules|\.venv|\.vscode\\extensions|plugins|extensions)\\",Opt);
    static readonly Regex MediaSuffix=new Regex(@"(?:_(?:master|lossless|raw|4K\d*|1080p\d*|2K\d*|final|export))*(?:_ProRes.*)?$",Opt);
    static readonly Regex GenericPrefix=new Regex(@"^(?:\d{4,8}|IMG|VID|DSC|OBS|Desktop|Screen|QQ)+",Opt);
    static readonly Regex TrimStem=new Regex(@"[^\p{L}\p{N}]",Opt);
    class Node {
        internal string path,name;
        internal int depth,pending;
        internal Node parent;
        internal List<Node> dirs=new List<Node>();
        internal List<Node> files;
        internal long bytes,count;
        internal DateTime last,modified;
        internal bool blocked;
        internal DateTime Latest {get{return last>modified?last:modified;}}
    }
    readonly BlockingCollection<Node> work=new BlockingCollection<Node>();
    readonly ConcurrentBag<SweepItem> hits=new ConcurrentBag<SweepItem>();
    readonly ConcurrentBag<TopDir> top=new ConcurrentBag<TopDir>();
    readonly DateTime now=DateTime.UtcNow;
    readonly string[] reserved;
    long count,skips;
    int roots;
    volatile string current="";
    public volatile bool done,cancel;
    public string error;
    public SweepItem[] items=new SweepItem[0];
    public TopDir[] topDirs=new TopDir[0];
    public long FileCount {get{return Interlocked.Read(ref count);}}
    public long Skipped {get{return Interlocked.Read(ref skips);}}
    public string Current {get{return current;}}
    public static string Size(long n){
        if(n>=1024*MB)return (n/(1024.0*MB)).ToString("0.00")+" GB";
        if(n>=MB)return ((double)n/MB).ToString("0.00")+" MB";
        return n>=1024?(n/1024.0).ToString("0.0")+" KB":n+" B";
    }
    public static bool Overlap(string a,string b){return SafetyGuard.Under(a,b)||SafetyGuard.Under(b,a);}
    public DeepScan(string[] paths,string[] exclude) {
        reserved=exclude??new string[0];
        foreach(string path in paths) {
            if(!SafetyGuard.NoLinks(path)||!Directory.Exists(path))continue;
            roots++;work.Add(new Node{path=path});
        }
        if(roots==0){error="没有就绪的固定盘";done=true;return;}
        Thread thread=new Thread(new ThreadStart(Run));thread.IsBackground=true;thread.Start();
    }
    void Run(){
        try {
            Thread[] workers=new Thread[8];
            for(int k=0;k<8;k++) {
                workers[k]=new Thread(new ThreadStart(Worker));workers[k].IsBackground=true;workers[k].Start();
            }
            foreach(Thread worker in workers)worker.Join();
            List<SweepItem> list=new List<SweepItem>();
            // Prefer the outer suggestion. A retained directory locks out nested suggestions.
            foreach(SweepItem i in hits.OrderBy(delegate(SweepItem x){return x.path.Length;})){
                if(Array.Exists(reserved,delegate(string s){return Overlap(s,i.path);})||
                    list.Exists(delegate(SweepItem e){return Overlap(e.path,i.path);}))continue;
                list.Add(i);
            }
            items=list.OrderByDescending(delegate(SweepItem x){return x.sizeBytes;}).ToArray();
            topDirs=top.OrderByDescending(delegate(TopDir t){return t.sizeBytes;}).Take(15).ToArray();
        }catch{error="扫描中断，请重新扫描";}finally{done=true;}
    }
    void Worker(){
        try{
            foreach(Node n in work.GetConsumingEnumerable()){
                if(cancel)break;
                current=n.path;
                Walk(n);
                n.pending=n.dirs.Count+1;
                foreach(Node child in n.dirs)work.Add(child);
                Finish(n);
            }
        }catch{error="遍历中断，请重试";cancel=true;work.CompleteAdding();}
    }
    void Walk(Node n){
        try {
            if(!SafetyGuard.Plain(new DirectoryInfo(n.path))){n.blocked=true;return;}
            foreach(FileSystemInfo entry in new DirectoryInfo(n.path).EnumerateFileSystemInfos()){
                if(cancel)return;
                try {
                    if(!SafetyGuard.Plain(entry)){n.blocked=true;Interlocked.Increment(ref skips);continue;}
                    string p=entry.FullName;
                    if(entry is DirectoryInfo){
                        if(SafetyGuard.Under(p,SafetyGuard.ToolRoot)||SafetyGuard.IC.Equals(entry.Name,"$RECYCLE.BIN")||
                            SafetyGuard.Protected(p)){n.blocked=true;continue;}
                        n.dirs.Add(new Node{parent=n,path=p,name=entry.Name,depth=n.depth+1,modified=entry.LastWriteTimeUtc});
                    }else{
                        long len=((FileInfo)entry).Length;
                        Interlocked.Increment(ref count);
                        DateTime when=entry.LastWriteTimeUtc;
                        n.count++;n.bytes+=len;if(when>n.last)n.last=when;
                        if(SafetyGuard.Protected(p)){n.blocked=true;continue;}
                        string ext=entry.Extension.ToLowerInvariant();
                        if((ext==".mp4"&&len>0)||((ext==".mov"||ext==".mkv")&&len>=500*MB)||
                            ((ext==".zip"||ext==".rar"||ext==".7z")&&len>=50*MB)){
                            if(n.files==null)n.files=new List<Node>();
                            n.files.Add(new Node{path=p,name=entry.Name,bytes=len,last=when,count=1});
                        }
                    }
                }catch{n.blocked=true;Interlocked.Increment(ref skips);}
            }
        }catch{n.blocked=true;Interlocked.Increment(ref skips);}
    }
    void Finish(Node n){
        while(n!=null && Interlocked.Decrement(ref n.pending)==0){
            foreach(Node d in n.dirs){
                n.bytes+=d.bytes;n.count+=d.count;n.blocked|=d.blocked;
                if(d.last>n.last)n.last=d.last;
            }
            if(n.depth>0&&n.depth<=2&&n.bytes>0)top.Add(new TopDir{path=n.path,depth=n.depth,sizeBytes=n.bytes});
            Detect(n);
            n.files=null;n.dirs=null;
            Node parent=n.parent;n.parent=null;
            if(parent==null && Interlocked.Decrement(ref roots)==0)work.CompleteAdding();
            n=parent;
        }
    }
    void Suggest(Node n,string kind,string risk,string title,string desc,string consequence,params string[] evidence){
        if(n.blocked||n.bytes<=0||!SafetyGuard.ValidateTarget(n.path,kind))return;
        bool folder=n.depth>0;
        bool active=folder&&n.last>=now.AddMinutes(-30);
        SweepItem i=new SweepItem{stage="deep",category=kind,kind=kind,risk=risk,title=title+" · "+n.name,
            plainDesc=desc,consequence=consequence,evidence=evidence,path=n.path,drive=n.path.Substring(0,1),
            sizeBytes=n.bytes,fileCount=n.count,lastWrite=n.last.ToLocalTime().ToString("s"),stamp=n.last.Ticks,folder=folder,
            activeLocked=active,activeReason=active?"最近 30 分钟仍有写入":null,forceDirect=n.count>2000};
        i.meta["kind"]=kind;hits.Add(i);
    }
    static string Stem(string name) {
        string stem=TrimStem.Replace(MediaSuffix.Replace(Path.GetFileNameWithoutExtension(name),""),"");
        // Keep the full stem for comparison so distinct dates or camera IDs cannot collapse together.
        return GenericPrefix.Replace(stem,"").Length>=2?stem:"";
    }
    static string Detail(Node n) {return n.name+" · "+Size(n.bytes)+" · "+n.Latest.ToLocalTime().ToString("yyyy-MM-dd HH:mm");}
    void Detect(Node n){
        List<Tuple<Version,Node>> versions=null;
        Dictionary<int,List<Node>> groups=null;
        foreach(Node d in n.dirs){
            Version version;
            if(VersionName.IsMatch(d.name)&&Version.TryParse(Regex.Replace(d.name,"^app-","",Opt),out version)){
                if(versions==null)versions=new List<Tuple<Version,Node>>();
                versions.Add(Tuple.Create(version,d));
            }
            Match m=Iteration.Match(d.name);
            if(m.Success){
                int key=1;while(!m.Groups[key].Success)key++;
                if(groups==null)groups=new Dictionary<int,List<Node>>();
                if(!groups.ContainsKey(key))groups[key]=new List<Node>();
                groups[key].Add(d);
            }
            if(d.bytes>=100*MB&&Cache.IsMatch(d.path))
                Suggest(d,"dev_cache","advanced","开发工具缓存","依赖下载和构建缓存","下次构建可能需要联网重新下载，离线项目请保留。",Detail(d));
            if(d.bytes>=300*MB&&d.last<now.AddMinutes(-30)&&
                (SafetyGuard.IC.Equals(d.name,"node_modules")||SafetyGuard.IC.Equals(d.name,"build"))&&!Runtime.IsMatch(d.path))
                Suggest(d,"build","advanced","大型依赖或构建目录","项目依赖或编译输出","请先确认能重建且没有手写文件，否则请保留。","删除后需在项目中重新 npm install 或重新编译。",Detail(d));
        }
        if(versions!=null && versions.Count>=2){
            Version latest=versions.Max(delegate(Tuple<Version,Node> v){return v.Item1;});
            foreach(Tuple<Version,Node> v in versions)if(v.Item1<latest&&v.Item2.bytes>=50*MB&&v.Item2.Latest<=now.AddDays(-7))
                Suggest(v.Item2,"version","review","疑似旧版软件","同目录下发现多个版本","旧版可能用于回退或兼容，请确认新版能用。","已存在新版 v"+latest+"，疑似旧版 v"+v.Item1);
        }
        if(groups!=null)foreach(List<Node> g in groups.Values)if(g.Count>=3&&g.Sum(delegate(Node d){return d.bytes;})>=1024*MB){
            foreach(Node d in g.OrderByDescending(delegate(Node x){return x.Latest;}).ThenByDescending(delegate(Node x){return x.name;}).Skip(2))
                if(d.last<now.AddMinutes(-30))Suggest(d,"iteration","advanced","实验历史副本","同一目录下有多轮实验结果","可能含独有素材或模型，核对内容后再选。","同组 "+g.Count+" 份，已排除最新两份。",Detail(d));
        }
        if(n.files==null)return;
        foreach(Node f in n.files){
            string ext=Path.GetExtension(f.name).ToLowerInvariant();
            if(ext==".mp4")continue;
            if(ext==".mov"||ext==".mkv"){
                string stem=Stem(f.name);
                if(stem.Length==0)continue;
                Node mp=n.files.Find(delegate(Node x){
                    if(!x.name.EndsWith(".mp4",StringComparison.OrdinalIgnoreCase))return false;
                    string video=Stem(x.name);
                    return video.Length>0&&(video.StartsWith(stem,StringComparison.OrdinalIgnoreCase)||stem.StartsWith(video,StringComparison.OrdinalIgnoreCase));
                });
                if(mp!=null)Suggest(f,"master","advanced","疑似无损母带","同目录有相似名称的 MP4","成片不能替代母带，请核对画质、时长与备份。","同目录已找到成片："+mp.name);
            }else{
                Node dir=n.dirs.Find(delegate(Node x){return SafetyGuard.IC.Equals(x.name,Path.GetFileNameWithoutExtension(f.name));});
                if(dir!=null&&dir.count>0&&dir.bytes>=f.bytes*0.8)Suggest(f,"archive","review","疑似已解压的压缩包","同名文件夹体积接近压缩包","请确认已完整解压，分卷包和原始备份请保留。",Detail(f),Detail(dir));
            }
        }
    }
}

public static class Catalog {
    static readonly object gate=new object();
    static readonly Dictionary<string,SweepItem> AllowedItems=new Dictionary<string,SweepItem>();
    static readonly Dictionary<string,string> views=new Dictionary<string,string>();
    static DeepScan deep;
    static bool merged;
    public static bool Running {get{lock(gate)return deep!=null&&!deep.done;}}
    public static void SetQuick(SweepItem[] items){
        lock(gate){
            if(Running)throw new InvalidOperationException();
            deep=null;views.Clear();AllowedItems.Clear();
            foreach(SweepItem i in items)AllowedItems.Add(i.id,i);
        }
    }
    public static void Start(string[] paths){
        lock(gate){
            if(Running)throw new InvalidOperationException();
            foreach(SweepItem i in AllowedItems.Values.ToArray())if(i.stage=="deep")AllowedItems.Remove(i.id);
            views.Clear();merged=false;
            deep=new DeepScan(paths,AllowedItems.Values.Select(delegate(SweepItem i){return i.path;}).Concat(new string[]{SafetyGuard.TempPath}).ToArray());
        }
    }
    public static string Status(){
        lock(gate){
            if(deep==null)return LocalServer.Json(new {state="idle",done=false});
            bool finished=deep.done;
            if(finished&&!merged){
                foreach(SweepItem i in deep.items)AllowedItems[i.id]=i;
                foreach(TopDir t in deep.topDirs)views[t.viewId]=t.path;
                merged=true;
            }
            return LocalServer.Json(new {state=finished?"done":"running",done=finished,fileCount=deep.FileCount,
                scannedFiles=deep.FileCount,currentDir=deep.Current,skipped=deep.Skipped,error=deep.error,
                items=finished?deep.items:null,topDirs=finished?deep.topDirs:null});
        }
    }
    public static SweepItem Find(string id){lock(gate){SweepItem item;return AllowedItems.TryGetValue(id,out item)?item:null;}}
    public static string View(string id){lock(gate){string path;return views.TryGetValue(id,out path)?path:null;}}
    public static void Forget(string id){lock(gate)AllowedItems.Remove(id);}
    public static void Stop(){lock(gate)if(deep!=null)deep.cancel=true;}
}
public sealed class LocalRequest {
    public string Method,Route,Query,Body;
    public readonly ManualResetEvent Ready=new ManualResetEvent(false);
    public int Code=500;
    public string Content="{}";
    public void Reply(int code,string data){Code=code;Content=data;Ready.Set();}
}
public sealed class LocalServer : IDisposable {
    readonly TcpListener listener;
    readonly Stopwatch uptime=Stopwatch.StartNew();
    readonly ConcurrentQueue<LocalRequest> requests=new ConcurrentQueue<LocalRequest>();
    readonly Dictionary<string,byte[]> assets=new Dictionary<string,byte[]>();
    readonly Semaphore slots=new Semaphore(40,40);
    readonly int idle;
    long beat=-1;
    volatile bool stop;
    public int Port;
    public readonly string Token;
    public static string Json(object data){return new JavaScriptSerializer{MaxJsonLength=Int32.MaxValue}.Serialize(data);}
    public LocalServer(int port,int idleSec,string web) {
        foreach(string file in new string[]{"index.html","style.css","app.js","treemap.js","dedup.js","memory.js"})
            assets["/"+file]=File.ReadAllBytes(Path.Combine(web,file));
        byte[] key=new byte[32];using(RNGCryptoServiceProvider rng=new RNGCryptoServiceProvider())rng.GetBytes(key);
        Token=BitConverter.ToString(key).Replace("-","").ToLowerInvariant();
        idle=idleSec;
        listener=new TcpListener(IPAddress.Loopback,port);listener.Start();
        Port=((IPEndPoint)listener.LocalEndpoint).Port;
        Thread t=new Thread(new ThreadStart(Accept));t.IsBackground=true;t.Start();
    }
    public bool Stopping {
        get{
            long last=Interlocked.Read(ref beat);
            return stop || (last<0?uptime.Elapsed.TotalSeconds>=180:uptime.ElapsedMilliseconds-last>=idle*1000L);
        }
    }
    public LocalRequest Take(){
        LocalRequest r;if(requests.TryDequeue(out r))return r;
        Thread.Sleep(20);return null;
    }
    void Accept(){
        try{
            while(!stop){
                TcpClient client=listener.AcceptTcpClient();
                if(!slots.WaitOne(0)){client.Close();continue;}
                ThreadPool.QueueUserWorkItem(delegate(object state){
                    using(TcpClient c=(TcpClient)state)try{Handle(c);}catch{}finally{slots.Release();}
                },client);
            }
        }catch{stop=true;}
    }
    static void Send(Stream stream,int code,string type,byte[] body){
        string title=code==200?"OK":code==202?"Accepted":code==403?"Forbidden":code==404?"Not Found":code==409?"Conflict":code==500?"Internal Server Error":"Bad Request";
        string head="HTTP/1.1 "+code+" "+title+"\r\nConnection: close\r\nContent-Type: "+type+"; charset=utf-8\r\nContent-Length: "+body.Length+
            "\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\nContent-Security-Policy: default-src 'self'; connect-src 'self'; img-src 'self' data:; style-src 'self' 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'; object-src 'none'\r\n\r\n";
        byte[] header=Encoding.ASCII.GetBytes(head);
        stream.Write(header,0,header.Length);stream.Write(body,0,body.Length);stream.Flush();
    }
    static void Reply(Stream stream,int code,string data){Send(stream,code,"application/json",Encoding.UTF8.GetBytes(data));}
    void Handle(TcpClient c){
        c.ReceiveTimeout=5000;c.SendTimeout=15000;
        NetworkStream stream=c.GetStream();
        List<byte> head=new List<byte>();
        while(head.Count<16384){
            int b=stream.ReadByte();if(b<0)return;head.Add((byte)b);
            int n=head.Count;if(n>=4&&b==10&&head[n-2]==13&&head[n-3]==10&&head[n-4]==13)break;
        }
        if(head.Count>=16384){Reply(stream,400,"{}");return;}
        string[] lines=Encoding.ASCII.GetString(head.ToArray()).Split(new string[]{"\r\n"},StringSplitOptions.RemoveEmptyEntries);
        string[] first=lines[0].Split(' ');
        if(first.Length!=3||first[2]!="HTTP/1.1"){Reply(stream,400,"{}");return;}
        Dictionary<string,string> headers=new Dictionary<string,string>(SafetyGuard.IC);
        for(int k=1;k<lines.Length;k++){
            int pos=lines[k].IndexOf(':');
            if(pos<=0||headers.ContainsKey(lines[k].Substring(0,pos))){Reply(stream,403,"{}");return;}
            headers.Add(lines[k].Substring(0,pos),lines[k].Substring(pos+1).Trim());
        }
        string host="127.0.0.1:"+Port,route=first[1].Split('?')[0],method=first[0];
        int length=0;
        if(headers.ContainsKey("Transfer-Encoding")||(headers.ContainsKey("Content-Length")&&!Int32.TryParse(headers["Content-Length"],out length))||length<0||length>256*1024){
            Reply(stream,400,"{}");return;
        }
        byte[] buf=new byte[length];
        for(int i=0;i<length;){int got=stream.Read(buf,i,length-i);if(got<=0)return;i+=got;}
        if(!headers.ContainsKey("Host")||headers["Host"]!=host||(headers.ContainsKey("Origin")&&headers["Origin"]!="http://"+host)){
            Reply(stream,403,"{}");return;
        }
        if(!route.StartsWith("/api/",StringComparison.Ordinal)){
            if(route=="/")route="/index.html";
            if(method!="GET"||!assets.ContainsKey(route)){Reply(stream,404,"{}");return;}
            Send(stream,200,route.EndsWith(".js")?"application/javascript":route.EndsWith(".css")?"text/css":"text/html",assets[route]);return;
        }
        if(!headers.ContainsKey("X-Session-Token")||headers["X-Session-Token"]!=Token){Reply(stream,403,"{\"error\":\"Forbidden\"}");return;}
        if(route=="/api/heartbeat"&&method=="POST"){Interlocked.Exchange(ref beat,uptime.ElapsedMilliseconds);Reply(stream,200,"{\"ok\":true}");return;}
        if(route=="/api/shutdown"&&method=="POST"){Reply(stream,200,"{\"ok\":true}");stop=true;return;}
        if(route=="/api/scan/deep/status"&&method=="GET"){Reply(stream,200,Catalog.Status());return;}
        string query=first[1].Length==route.Length?"":first[1].Substring(route.Length+1);
        LocalRequest r=new LocalRequest{Method=method,Route=route,Query=query,Body=Encoding.UTF8.GetString(buf)};
        requests.Enqueue(r);
        while(!r.Ready.WaitOne(200))if(stop)return;
        Reply(stream,r.Code,r.Content);r.Ready.Dispose();
    }
    public void Dispose(){stop=true;listener.Stop();Catalog.Stop();}
}
