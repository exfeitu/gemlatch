// Windows PowerShell 5.1 / .NET Framework. The network trust boundary is here,
// not in tray configuration. Never persist CDN query strings or proxy addresses.
using System;
using System.IO;
using System.IO.Compression;
using System.Collections.Generic;
using System.Diagnostics;
using System.Net;
using System.Security.Cryptography;
using System.Text.RegularExpressions;
using System.Web.Script.Serialization;

namespace GemLatch {
public sealed class ReleaseUpdate {
    const string Repo = "exfeitu/gemlatch";
    const string Releases = "https://github.com/" + Repo + "/releases/";
    const string Api = "https://api.github.com/repos/" + Repo + "/releases/latest";
    const int MaxZip = 64000000;
    readonly IWebProxy proxy;
    // Only bounded status fields cross the PowerShell runspace boundary.
    public System.Collections.IDictionary Progress;
    public int RelayPid;
    void Report(string key,object value) { if (Progress!=null) Progress[key]=value; }
    public static string Failure(Exception error) {
        if (error is GatewayBusy) return "busy";
        if (error is SwitchFailed) return "rollback";
        if (error is HomeMenuUnavailable) return "homemenu";
        var web=error as WebException;
        if (web!=null) {
            using (var response=web.Response as HttpWebResponse) {
                if (response!=null) {
                    if ((int)response.StatusCode==407) return "proxy";
                    if ((int)response.StatusCode==429 || response.Headers["X-RateLimit-Remaining"]=="0") return "limit";
                    return "server";
                }
            }
            if (web.Status==WebExceptionStatus.ProxyNameResolutionFailure) return "proxy";
            if (web.Status==WebExceptionStatus.Timeout) return "timeout";
            return "network";
        }
        if (error is TimeoutException) return "timeout";
        if (error is UnauthorizedAccessException || error is IOException) return "disk";
        return "validation";
    }
    public readonly List<string> Routes = new List<string>();
    public ReleaseUpdate() : this(WebRequest.GetSystemWebProxy()) {}
    internal ReleaseUpdate(IWebProxy network) { proxy = network; }
    static void Require(bool ok) { if (!ok) throw new InvalidDataException("Update validation failed."); }
    public static Version ParseTag(string tag) {
        Require(Regex.IsMatch(tag, @"\Av(0|[1-9]\d{0,7})\.(0|[1-9]\d{0,7})\.(0|[1-9]\d{0,7})\z"));
        Version v = new Version(tag.Substring(1));
        Require("v" + v == tag);
        return v;
    }
    public static Version BinaryVersion(string file) {
        var info = new ProcessStartInfo(file, "--version") {
            WorkingDirectory = Path.GetDirectoryName(file), CreateNoWindow = true,
            UseShellExecute = false, RedirectStandardOutput = true, RedirectStandardError = true
        };
        using (var process = Process.Start(info)) {
            if (!process.WaitForExit(8000)) { process.Kill(); throw new TimeoutException(); }
            string output = process.StandardOutput.ReadToEnd().Trim();
            Require(process.ExitCode == 0 && output.StartsWith("gemlatch ", StringComparison.OrdinalIgnoreCase));
            return ParseTag("v" + output.Substring(9));
        }
    }
    public static void ValidateHop(Uri next, bool api) {
        Require(next.Scheme == "https" && next.IsDefaultPort && next.UserInfo == "" && next.Fragment == "");
        if (api) Require(next.AbsoluteUri == Api);
        else Require(next.Host == "release-assets.githubusercontent.com" ||
                     next.Host == "objects.githubusercontent.com");
    }
    byte[] Fetch(string source, int limit, bool package=false) {
        var uri = new Uri(source);
        bool api = source == Api;
        var clock = Stopwatch.StartNew();
        for (int hop=0; hop<=4; hop++) {
            var request = (HttpWebRequest)WebRequest.Create(uri);
            request.AllowAutoRedirect = false;
            request.UserAgent = "GemLatch-Windows-Updater";
            request.Timeout = 25000;
            request.ReadWriteTimeout = 20000;
            request.Proxy = proxy;
            request.KeepAlive = false;
            request.CachePolicy = new System.Net.Cache.RequestCachePolicy(System.Net.Cache.RequestCacheLevel.NoCacheNoStore);
            bool via = proxy != null && !proxy.IsBypassed(uri) && proxy.GetProxy(uri) != uri;
            Routes.Add(uri.Host + (via ? " proxy" : " direct"));
            using (var response = (HttpWebResponse)request.GetResponse()) {
                int code = (int)response.StatusCode;
                if (code==301 || code==302 || code==303 || code==307 || code==308) {
                    uri = new Uri(uri, response.Headers["Location"]);
                    if (source==Releases+"latest")
                        return System.Text.Encoding.ASCII.GetBytes(LatestTag(uri));
                    Require(api || package || source.EndsWith("/SHA256SUMS.txt",StringComparison.Ordinal));
                    ValidateHop(uri,api);
                    continue;
                }
                Require(source!=Releases+"latest" && code == 200 && response.ContentLength <= limit);
                using (var input = response.GetResponseStream())
                using (var output = new MemoryStream()) {
                    byte[] buf = new byte[65536];
                    int n;
                    while ((n=input.Read(buf,0,buf.Length)) > 0) {
                        Require(output.Length+n <= limit && clock.Elapsed.TotalSeconds < (limit > 2097152 ? 600 : 90));
                        output.Write(buf,0,n);
                        if (package) Report("Percent",(int)(output.Length*100/limit));
                    }
                    return output.ToArray();
                }
            }
        }
        throw new InvalidDataException();
    }
    public class Asset { public string name, browser_download_url, digest; public int size; }
    // GitHub's own latest-release redirect excludes drafts and prereleases.
    // Never scrape release notes, use a mirror, or forward a GitHub credential.
    static string LatestTag(Uri location) {
        Require(location.AbsoluteUri.StartsWith(Releases+"tag/",StringComparison.Ordinal));
        string tag=location.AbsoluteUri.Substring((Releases+"tag/").Length);
        ParseTag(tag);
        return tag;
    }
    static Asset WebAsset(string html,string tag,string name,int limit) {
        ParseTag(tag);
        string path="/"+Repo+"/releases/download/"+tag+"/"+name;
        string digest=null;
        foreach(var row in html.Split(new[]{"</li>"},StringSplitOptions.None)) {
            string href="href=\""+path+"\"";
            int first=row.IndexOf(href,StringComparison.Ordinal);
            if (first<0) continue;
            Require(first==row.LastIndexOf(href,StringComparison.Ordinal));
            var matches=Regex.Matches(row,@">sha256:([0-9a-f]{64})</span>");
            Require(digest==null && matches.Count==1);
            digest="sha256:"+matches[0].Groups[1].Value;
        }
        Require(digest!=null);
        return new Asset{name=name,browser_download_url="https://github.com"+path,digest=digest,size=limit};
    }
    Release WebRelease(Version current) {
        string tag=System.Text.Encoding.ASCII.GetString(Fetch(Releases+"latest",8192));
        var release=new Release{tag_name=tag,html_url=Releases+"tag/"+tag,draft=false,prerelease=false};
        if (ParseTag(tag)>current) {
            string html=System.Text.Encoding.UTF8.GetString(Fetch(Releases+"expanded_assets/"+tag,2097152));
            release.assets=new[]{WebAsset(html,tag,Package(tag)+".zip",MaxZip),
                                  WebAsset(html,tag,"SHA256SUMS.txt",65536)};
        }
        return release;
    }
    public class Release { public string tag_name, html_url; public bool? draft, prerelease; public Asset[] assets; }
    static string Hash(byte[] data) {
        using (var sha=SHA256.Create()) return BitConverter.ToString(sha.ComputeHash(data)).Replace("-","").ToLowerInvariant();
    }
    static string Package(string tag) { return "gemlatch-"+tag+"-windows-x86_64"; }
    static Asset Find(Release r, string name, int max) {
        Asset result=null;
        foreach (Asset a in r.assets) {
            if (a.name != name) continue;
            Require(result==null && a.size>0 && a.size<=max &&
                a.browser_download_url == Releases+"download/"+r.tag_name+"/"+name &&
                Regex.IsMatch(a.digest,@"\Asha256:[a-f0-9]{64}\z"));
            result=a;
        }
        Require(result != null);
        return result;
    }
    static bool Valid(Asset asset, byte[] data) {
        return data.Length==asset.size && "sha256:"+Hash(data)==asset.digest;
    }
    byte[] Download(Asset asset,bool bounded=false) {
        bool package=asset.name.EndsWith(".zip",StringComparison.Ordinal);
        if (package) Report("Percent",0);
        byte[] data = Fetch(asset.browser_download_url,asset.size,package);
        if (bounded) asset.size=data.Length;
        Require(Valid(asset,data));
        return data;
    }
    static void Plain(string path) {
        try { Require((File.GetAttributes(path) & FileAttributes.ReparsePoint)==0); }
        catch (FileNotFoundException) {}
        catch (DirectoryNotFoundException) {}
    }
    static string Local(string root,string relative) {
        Plain(root);
        foreach (var part in relative.Split('/')) {
            root=Path.Combine(root,part);
            Plain(root);
        }
        return root;
    }
    public static void Repair(string root) {
        string cache=Local(Path.GetFullPath(root),".runtime/updates");
        string journal=Local(cache,"pending");
        if (!Directory.Exists(journal)) return;
        using (var guard=new FileStream(Local(cache,"lock"),FileMode.OpenOrCreate,FileAccess.ReadWrite,FileShare.None)) {
            if (Directory.Exists(journal)) Recover(root,journal);
        }
    }
    // The local receipt is a UI hint only. Never install from it. Run always
    // re-fetches the trusted release and manifest, including after a restart.
    static void Remember(string cache,string tag,Asset zip) {
        string receipt=Local(cache,"ready.txt");
        string tmp=Local(cache,Guid.NewGuid().ToString("N")+".part");
        try {
            using (var fs=new FileStream(tmp,FileMode.CreateNew,FileAccess.Write))
            using (var writer=new StreamWriter(fs)) {
                writer.WriteLine(tag);
                writer.WriteLine(zip.digest);
            }
            if (File.Exists(receipt)) File.Replace(tmp,receipt,null); else File.Move(tmp,receipt);
        } finally { if (File.Exists(tmp)) File.Delete(tmp); }
    }
    public string Inspect(string root) {
        root=Path.GetFullPath(root);
        Version current=BinaryVersion(Local(root,"gemlatch.exe"));
        Report("Current","v"+current);
        string cache=Local(root,".runtime/updates");
        string receipt=Local(cache,"ready.txt");
        if (!File.Exists(receipt)) {
            // Pre-0.8.4 downloads have no receipt. Only advertise a pending
            // check; a filename alone must never enable the install command.
            if (Directory.Exists(cache)) {
                foreach (var archivePath in Directory.EnumerateFiles(cache,"gemlatch-v*-windows-x86_64.zip")) {
                    var match=Regex.Match(Path.GetFileName(archivePath),
                        @"\Agemlatch-(v\d{1,8}\.\d{1,8}\.\d{1,8})-windows-x86_64\.zip\z");
                    Version found;
                    if (match.Success && Version.TryParse(match.Groups[1].Value.Substring(1),out found)
                        && found>current && "v"+found==match.Groups[1].Value) {
                        Report("Pending",true);
                        break;
                    }
                }
            }
            return "";
        }
        Require(new FileInfo(receipt).Length<=256);
        string[] info=File.ReadAllLines(receipt);
        Require(info.Length==2);
        if (ParseTag(info[0])<=current) return "";
        string path=Local(cache,Package(info[0])+".zip");
        if (!File.Exists(path)) return "";
        long size=new FileInfo(path).Length;
        Require(size>0 && size<=MaxZip);
        byte[] bytes=File.ReadAllBytes(path);
        Require(info[1]=="sha256:"+Hash(bytes));
        CheckTrayCompatibility(root,info[0],bytes);
        return info[0];
    }
    public string Run(string root, bool install, string expected) {
        root=Path.GetFullPath(root);
        string exe=Local(root,"gemlatch.exe");
        string cache=Local(root,".runtime/updates");
        Directory.CreateDirectory(cache);
        using (var guard=new FileStream(Local(cache,"lock"),FileMode.OpenOrCreate,FileAccess.ReadWrite,FileShare.None)) {
            string journal=Local(cache,"pending");
            if (Directory.Exists(journal)) {
                Require(install);
                Recover(root,journal);
            }
            Version current=BinaryVersion(exe);
            Report("Current","v"+current);
            Release r;
            bool web=false;
            try {
                var json=System.Text.Encoding.UTF8.GetString(Fetch(Api,2097152));
                r=new JavaScriptSerializer().Deserialize<Release>(json);
            } catch(WebException error) {
                var response=error.Response as HttpWebResponse;
                if (response==null || ((int)response.StatusCode!=429 &&
                    ((int)response.StatusCode!=403 || response.Headers["X-RateLimit-Remaining"]!="0"))) throw;
                response.Dispose();
                web=true;
                Report("WebFallback",true);
                r=WebRelease(current);
            }
            string tag=r.tag_name;
            Require(r.draft==false && r.prerelease==false && r.html_url==Releases+"tag/"+tag);
            if (ParseTag(tag)<=current) {
                Require(!install);
                string previous=Local(cache,"ready.txt");
                if (File.Exists(previous)) File.Delete(previous);
                return "";
            }
            Report("Latest",tag);
            if (install) Require(expected==tag);
            Asset zip=Find(r,Package(tag)+".zip",MaxZip);
            Asset sums=Find(r,"SHA256SUMS.txt",65536);
            string manifest=System.Text.Encoding.ASCII.GetString(Download(sums,web));
            string[] lines=Array.FindAll(manifest.Replace("\r","").Split('\n'),x=>x.EndsWith(zip.name,StringComparison.Ordinal));
            Require(lines.Length==1 && lines[0]==zip.digest.Substring(7)+"  "+zip.name);
            string path=Local(cache,zip.name);
            byte[] bytes=File.Exists(path) && new FileInfo(path).Length<=zip.size ? File.ReadAllBytes(path) : null;
            if (bytes==null || !(web ? "sha256:"+Hash(bytes)==zip.digest : Valid(zip,bytes))) {
                bytes=Download(zip,web);
                string temp=Local(cache,Guid.NewGuid().ToString("N")+".part");
                try {
                    File.WriteAllBytes(temp,bytes);
                    if (File.Exists(path)) File.Replace(temp,path,null); else File.Move(temp,path);
                } finally { File.Delete(temp); }
            }
            Report("Percent",100);
            CheckTrayCompatibility(root,tag,bytes);
            Remember(cache,tag,zip);
            if (install) ApplyWithRelay(root,cache,tag,bytes,RelayPid);
            return tag;
        }
    }

    // Package data never controls a destination. Preserve local policy, tray
    // preferences, credentials, third-party binaries and runtime state verbatim.
    static readonly string[] Files = {
        "start.bat","start-delegate.bat","scripts/portable.ps1","scripts/start.ps1",
        "scripts/stop.ps1","scripts/rotate-key.ps1","scripts/start-chrome.ps1",
        "scripts/verify-public.ps1","scripts/tray/gemlatch-tray.ps1","scripts/tray/TrayMenu.cs",
        "scripts/tray/probe.ps1","scripts/tray/notifications.ps1","scripts/tray/render-icons.ps1","scripts/tray/gemlatch.svg",
        "scripts/tray/Preview.cs","scripts/tray/build-preview.ps1","scripts/tray/test-tray.ps1",
        "scripts/ReleaseUpdate.cs","scripts/update.ps1","gemlatch.exe"
    };
    static void Extract(byte[] bytes,string tag,string stage) {
        string prefix=Package(tag)+"/";
        var seen=new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        long total=0;
        using (var archive=new ZipArchive(new MemoryStream(bytes),ZipArchiveMode.Read)) {
            Require(archive.Entries.Count<=256);
            foreach (var entry in archive.Entries) {
                string name=entry.FullName;
                Require(name.StartsWith(prefix,StringComparison.Ordinal) &&
                    !name.Contains("..") && !name.Contains("//") &&
                    Regex.IsMatch(name,@"\A[a-zA-Z0-9_./-]+\z") && seen.Add(name) &&
                    (entry.ExternalAttributes&1024)==0 && ((entry.ExternalAttributes>>16)&61440)!=40960);
                string rel=name.Substring(prefix.Length);
                if (rel=="" || rel=="scripts/" || rel=="scripts/tray/" ||
                    rel=="allowlist.toml" || rel=="LICENSE" || rel=="NOTICE" ||
                    rel=="README.md" || rel=="README.zh-CN.md" || rel=="scripts/tray/README.md" ||
                    rel.StartsWith("docs/",StringComparison.Ordinal) || rel.StartsWith("examples/",StringComparison.Ordinal)) continue;
                Require(Array.IndexOf(Files,rel)>=0 && entry.Length>0 && entry.Length<=96000000);
                total+=entry.Length;
                Require(total<=128000000);
                string path=Local(stage,rel);
                Directory.CreateDirectory(Path.GetDirectoryName(path));
                using (var src=entry.Open())
                using (var dst=new FileStream(path,FileMode.CreateNew,FileAccess.Write)) {
                    byte[] buf=new byte[65536];
                    int n;
                    while ((n=src.Read(buf,0,buf.Length))>0) {
                        Require(dst.Length+n<=entry.Length);
                        dst.Write(buf,0,n);
                    }
                    Require(dst.Length==entry.Length);
                    dst.Flush(true);
                }
            }
        }
        foreach (string rel in Files) {
            if (tag=="v0.8.2" && (rel=="scripts/tray/notifications.ps1" || rel=="scripts/portable.ps1" || rel=="scripts/update.ps1" || rel=="scripts/ReleaseUpdate.cs")) continue;
            Require(File.Exists(Local(stage,rel)));
        }
        Require(BinaryVersion(Local(stage,"gemlatch.exe"))==ParseTag(tag));
    }
    // Virus scanners and a just-exited --version process can briefly keep a
    // file mapped. Retry only Windows sharing violations / access denied.
    static void RetryBusy(Action operation) {
        for (int i=0;;i++) {
            try { operation(); return; }
            catch (Exception ex) {
                int code=ex.HResult & 65535;
                if (i>=5 || !(ex is IOException || ex is UnauthorizedAccessException) ||
                    (code!=5 && code!=32 && code!=33 && code!=1224)) throw;
                System.Threading.Thread.Sleep(100*(i+1));
            }
        }
    }
    static void Retire(string cache,string pending,string label) {
        string dest=Local(cache,label+"-"+Guid.NewGuid().ToString("N"));
        RetryBusy(()=>Directory.Move(pending,dest));
    }
    static void Recover(string root,string pending) {
        string cache=Path.GetDirectoryName(pending);
        if (File.Exists(Local(pending,"committed"))) { Retire(cache,pending,"backup"); return; }
        // File.Replace leaves the original at old/ only if the atomic swap
        // took place. Newly created files are marked before moving them.
        for (int i=Files.Length-1;i>=0;i--) {
            string rel=Files[i], old=Local(pending,"old/"+rel);
            if (File.Exists(old)) {
                string dest=Local(root,rel);
                RetryBusy(()=> {
                    if (File.Exists(dest)) File.Replace(old,dest,null); else File.Move(old,dest);
                });
            } else if (File.Exists(Local(pending,"new-"+i)) && !File.Exists(Local(pending,"stage/"+rel))) {
                RetryBusy(()=>File.Delete(Local(root,rel)));
            }
        }
        Retire(cache,pending,"rolled-back");
    }
    sealed class HomeMenuUnavailable : NotSupportedException {}
    // A pinned laptop may still be running an older gateway. A newer binary
    // alone is insufficient: an older tray would silently hide the shortcuts.
    static void CheckTrayCompatibility(string root,string tag,byte[] bytes) {
        string file=Local(root,"scripts/tray/config.json");
        if (!File.Exists(file)) return;
        var config=new JavaScriptSerializer().DeserializeObject(File.ReadAllText(file)) as IDictionary<string,object>;
        Require(config!=null);
        bool needed=false;
        foreach (var pair in config) {
            if (String.Equals(pair.Key,"HomeComputer",StringComparison.OrdinalIgnoreCase) && pair.Value!=null)
                needed=true;
        }
        if (!needed) return;
        using (var zip=new ZipArchive(new MemoryStream(bytes),ZipArchiveMode.Read)) {
            var entry=zip.GetEntry(Package(tag)+"/scripts/tray/gemlatch-tray.ps1");
            if (entry!=null && entry.Length<=1048576) {
                using (var reader=new StreamReader(entry.Open())) {
                    var head=new char[512];
                    string text=new string(head,0,reader.ReadBlock(head,0,head.Length));
                    if (Regex.IsMatch(text,@"(?m)^# GemLatch-Capability: HomeComputer/1\r?$")) return;
                }
            }
        }
        throw new HomeMenuUnavailable();
    }
    static void Apply(string root,string cache,string tag,byte[] bytes) {
        ApplyWithRelay(root,cache,tag,bytes,0);
    }
    sealed class SwitchFailed : Exception {}
    sealed class GatewayBusy : Exception {}
    static void Handoff(string pending,int pid,string previous,string next,string tag) {
        string message=pid+" "+previous+" "+next+" "+tag.Substring(1);
        string tmp=Local(pending,"switch.tmp");
        File.WriteAllText(tmp,message);
        File.Move(tmp,Local(pending,"switch"));
        var watch=Stopwatch.StartNew();
        while (watch.Elapsed.TotalSeconds<35) {
            if (File.Exists(Local(pending,"busy"))) throw new GatewayBusy();
            if (File.Exists(Local(pending,"rejected"))) break;
            string ack=Local(pending,"accepted");
            if (File.Exists(ack) && File.ReadAllText(ack)==message) return;
            System.Threading.Thread.Sleep(50);
        }
        throw new SwitchFailed();
    }
    static void ApplyWithRelay(string root,string cache,string tag,byte[] bytes,int relayPid) {
        CheckTrayCompatibility(root,tag,bytes);
        string pending=Local(cache,"pending");
        Directory.CreateDirectory(pending);
        try {
            Extract(bytes,tag,Local(pending,"stage"));
            string exe=Local(root,"gemlatch.exe");
            Require(ParseTag(tag)>BinaryVersion(exe));
            string previous=relayPid>0 ? Hash(File.ReadAllBytes(exe)) : "";
            for (int i=0;i<Files.Length;i++) {
                string rel=Files[i], src=Local(pending,"stage/"+rel);
                if (!File.Exists(src)) continue;
                string dest=Local(root,rel), old=Local(pending,"old/"+rel);
                Directory.CreateDirectory(Path.GetDirectoryName(dest));
                if (File.Exists(dest)) {
                    Directory.CreateDirectory(Path.GetDirectoryName(old));
                    RetryBusy(()=>File.Replace(src,dest,old));
                } else {
                    File.WriteAllText(Local(pending,"new-"+i),"new");
                    RetryBusy(()=>File.Move(src,dest));
                }
            }
            Require(BinaryVersion(exe)==ParseTag(tag));
            if (relayPid>0) Handoff(pending,relayPid,previous,Hash(File.ReadAllBytes(exe)),tag);
            File.WriteAllText(Local(pending,"committed"),tag);
        } catch {
            Recover(root,pending);
            throw;
        }
        // The executable and commit marker have already been verified. A busy
        // backup folder can be retired by Repair without undoing this update.
        try { Retire(cache,pending,"backup"); }
        catch (IOException) {}
        catch (UnauthorizedAccessException) {}
    }
}
}
