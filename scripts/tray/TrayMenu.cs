using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Runtime.InteropServices;
using System.Net.NetworkInformation;
using System.Windows.Forms;
using Microsoft.Win32;

namespace GemLatch {
    public sealed class CompanionServiceSpec {
        public string Id="", Name="", Tooltip="", OpenLabel="", RestartLabel="";
        public bool CanOpen, CanRestart;
    }
    public sealed class CompanionTaskSpec {
        public string Id="", Label="", LogLabel="";
        public bool HasLog;
    }
    public sealed class CompanionFolderSpec {
        public string Id="", Label="";
    }
    public sealed class CompanionConfig {
        public string MenuTitle="扩展服务与工具";
        public List<CompanionServiceSpec> Services=new List<CompanionServiceSpec>();
        public List<CompanionTaskSpec> Tasks=new List<CompanionTaskSpec>();
        public List<CompanionFolderSpec> Folders=new List<CompanionFolderSpec>();
    }

    // The UI receives only typed status codes and safe display metadata.
    public sealed class Snapshot {
        public string Gateway="checking", Tunnel="checking", Remote="checking", Version="", Stamp="";
        public string HomeState="checking";
        public readonly Dictionary<string,string> HomeServices=new Dictionary<string,string>();
        public int Port=13006, ApiPort=4040, Tools, Processes;
        public bool CanCopy, HasLog, Login, LoginBusy, Refreshing;
        public string LoginHint="";
        public string Operation="", RemoteOperation="", UpdateLabel="检查更新";
        public bool UpdateBusy, GuardPair, GuardRemote;
        public bool HotReady,AutoHot;
        public string InstalledTag="", LatestTag="", UpdateHint="", UpdateSummary="";
        public Dictionary<string,string> CompanionStates=new Dictionary<string,string>();
        public Dictionary<string,string> CompanionHints=new Dictionary<string,string>();
        public string Pair {
            get {
                if (Gateway=="error" || Tunnel=="error" || Tunnel=="lost" || (Tunnel=="online" && Gateway=="off")) return "alert";
                if (Gateway=="online") return Tunnel=="online" ? "online" : "local";
                return Operation=="start" || Operation=="restart" ? "local" : "offline";
            }
        }
        public static string Label(string state) {
            switch(state) {
                case "off": return "已关闭";
                case "online": return "已连接";
                case "starting": return "启动中";
                case "connecting": return "连接中";
                case "stopping": return "停止中";
                case "lost": return "已断开";
                case "unknown": return "状态未知";
                case "unverified": return "连接待确认";
                case "error": return "异常";
                default: return "检测中";
            }
        }
        public static string HomeServiceLabel(string key,string state) {
            switch(state){
                case "online": return key=="ssh"?"免密可用":key=="code"?"环境就绪":
                    key=="review" || key=="hapi"?"页面正常":"可访问";
                case "missing": return key=="code"?"缺少工具":"未映射";
                case "folder": return "目录不可用";
                case "blocked": return "需要认证";
                case "lost": return "不可达";
                case "error": return "响应异常";
                case "off": return "主机离线";
                case "local": return "本机未连接";
                case "checking": return "检测中";
                default: return "待确认";
            }
        }
        public static string HomeLabel(string state) {
            switch(state) {
                case "online": return "在线";
                case "off": return "离线";
                case "lost": return "暂不可达";
                case "local": return "本机未连接";
                case "checking": return "检测中";
                default: return "待确认";
            }
        }
        public static string ServiceLabel(string state) {
            return state=="online" ? "运行正常" : state=="error" ? "无响应" : Label(state);
        }
        public string GatewayText { get { return ServiceLabel(Gateway); } }
        public string RemoteIcon { get { return Remote=="online"?"on":Remote=="off"?"off":"starting"; } }
        public string Tip { get { return "GemLatch "+GatewayText+" · ngrok "+Label(Tunnel)+"\nRemote "+Label(Remote); } }
    }

    public sealed class TrayMenu : IDisposable {
        [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
        [DllImport("shcore.dll")] static extern int GetDpiForMonitor(IntPtr monitor, int type, out uint x,out uint y);
        [DllImport("user32.dll")] static extern IntPtr MonitorFromPoint(Point p, int flags);
        [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr h,int attr,ref int value,int size);
        public static void EnableDpi() {
            try { SetThreadDpiAwarenessContext(new IntPtr(-4)); } catch(EntryPointNotFoundException) {}
            Application.EnableVisualStyles();
        }
        public static int Dpi() {
            try {
                uint x,y;
                if(GetDpiForMonitor(MonitorFromPoint(Cursor.Position,2),0,out x,out y)==0) return (int)x;
            } catch (DllNotFoundException) {} catch (EntryPointNotFoundException) {}
            using(var g=Graphics.FromHwnd(IntPtr.Zero))return (int)g.DpiX;
        }


        [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr hwnd);

        // Delay only a left click. Opening on mouse-down would swallow the shell's double-click.
        readonly Timer singleClick=new Timer();
        Point anchor;
        NotifyIcon owner;
        public event Action ActivatePanel;
        // SystemEvents runs off the UI thread. Only consume the flag on a timer tick.
        int resumed;
        volatile bool suspended;
        public bool Suspended {get{return suspended;}}
        void OnAvailability(object sender, NetworkAvailabilityEventArgs e){
            if(e.IsAvailable)System.Threading.Interlocked.Exchange(ref resumed,1);
        }
        void OnPower(object sender,PowerModeChangedEventArgs e){
            if(e.Mode==PowerModes.Suspend)suspended=true;
            if(e.Mode==PowerModes.Resume){
                System.Threading.Interlocked.Exchange(ref resumed,1);
                suspended=false;
            }
        }
        public bool TakeResume(){return System.Threading.Interlocked.Exchange(ref resumed,0)!=0;}
        public void Attach(NotifyIcon icon){
            if(owner!=null)throw new InvalidOperationException("Already attached");
            SystemEvents.PowerModeChanged+=OnPower;
            NetworkChange.NetworkAvailabilityChanged+=OnAvailability;
            owner=icon;
            icon.ContextMenuStrip=Root;
            icon.MouseDown+=TrayDown;
            icon.MouseClick+=TrayClick;
            icon.MouseDoubleClick+=TrayDoubleClick;
            singleClick.Tick+=OpenPending;
        }
        void TrayDown(object sender,MouseEventArgs e){
            if(e.Button!=MouseButtons.Left || e.Clicks>1)singleClick.Stop();
        }
        void TrayClick(object sender,MouseEventArgs e){
            if(e.Button!=MouseButtons.Left || e.Clicks!=1)return;
            singleClick.Stop();
            anchor=Cursor.Position;
            singleClick.Interval=SystemInformation.DoubleClickTime;
            singleClick.Start();
        }
        void TrayDoubleClick(object sender,MouseEventArgs e){
            singleClick.Stop();
            if(e.Button==MouseButtons.Left && ActivatePanel!=null)ActivatePanel();
        }
        void OpenPending(object sender,EventArgs e){
            singleClick.Stop();
            if(owner==null || !owner.Visible || Root.Visible)return;
            var area=Screen.FromPoint(anchor).WorkingArea;
            Prepare();
            var size=Root.GetPreferredSize(Size.Empty);
            int x=Math.Max(area.Left,Math.Min(anchor.X-size.Width/2,area.Right-size.Width));
            int y=anchor.Y>=area.Top+area.Height/2?anchor.Y-size.Height-Px(4):anchor.Y+Px(4);
            Root.Show(new Point(x,Math.Max(area.Top,Math.Min(y,area.Bottom-size.Height))));
            if(Root.Visible)SetForegroundWindow(Root.Handle);
        }

        sealed class Paper : ToolStripRenderer {
            readonly TrayMenu ui;
            public Paper(TrayMenu u){ui=u;}
            protected override void OnRenderToolStripBackground(ToolStripRenderEventArgs e){e.Graphics.Clear(ui.surface);}
            protected override void OnRenderToolStripBorder(ToolStripRenderEventArgs e){}
            protected override void OnRenderSeparator(ToolStripSeparatorRenderEventArgs e){
                using(var p=new Pen(ui.line))e.Graphics.DrawLine(p,-2,e.Item.Height/2,e.Item.Width+2,e.Item.Height/2);
            }
        }
        sealed class Row : ToolStripMenuItem {
            readonly TrayMenu ui;
            public string Hint="",State="",ActionKey;
            public readonly bool Status;
            public Row(TrayMenu u,string key,string text,bool isStatus=false) {
                ui=u;Name=ActionKey=key;Text=text;Status=isStatus;AutoSize=false;AutoToolTip=false;
                if(Status){Enabled=false;AccessibleRole=AccessibleRole.StaticText;}
            }
            protected override void OnPaint(PaintEventArgs e){ui.PaintRow(this,e.Graphics);}
            protected override void OnClick(EventArgs e){
                if(!Enabled || Status || HasDropDownItems)return;
                ui.Root.Close();
                if(ui.Command!=null)ui.Command(ActionKey);
            }
        }
        sealed class Menu : ContextMenuStrip {
            readonly TrayMenu ui;
            Shadow shadow;
            internal Row Hover {get;private set;}
            void SetHover(Row row){
                if(Hover==row)return;
                var previous=Hover;
                Hover=row;
                if(previous!=null)previous.Invalidate();
                if(row!=null)row.Invalidate();
            }
            protected override void OnMouseMove(MouseEventArgs e){
                base.OnMouseMove(e);
                SetHover(GetItemAt(e.Location) as Row);
            }
            protected override void OnMouseLeave(EventArgs e){
                SetHover(null);
                base.OnMouseLeave(e);
            }
            protected override bool ProcessDialogKey(Keys keyData){
                SetHover(null);
                return base.ProcessDialogKey(keyData);
            }
            protected override bool ProcessCmdKey(ref Message msg,Keys key){
                SetHover(null);
                return base.ProcessCmdKey(ref msg,key);
            }
            public Menu(TrayMenu u){
                ui=u;ShowImageMargin=false;ShowCheckMargin=false;ShowItemToolTips=true;
                DropShadowEnabled=false;Renderer=new Paper(ui);AutoSize=true;
            }
            protected override Padding DefaultPadding {
                get {
                    int v=ui==null?0:ui.Px(12);
                    return new Padding(0,v,0,v);
                }
            }
            public void Round(){
                if(Width<=1 || Height<=1 || ui.scale==0)return;
                using(var path=ui.Outline(ClientRectangle,12))Region=new Region(path);
            }
            protected override void OnSizeChanged(EventArgs e){
                base.OnSizeChanged(e);
                if(ui!=null && ui.scale>0){Round();SyncShadow();}
            }
            protected override void OnLocationChanged(EventArgs e){base.OnLocationChanged(e);SyncShadow();}
            void SyncShadow(){if(shadow!=null && Visible)shadow.Place(this);}
            protected override void OnOpened(EventArgs e){
                Round();
                if(shadow==null)shadow=new Shadow(ui);
                SyncShadow();
                base.OnOpened(e);
            }
            protected override void OnVisibleChanged(EventArgs e){
                if(!Visible)Hover=null;
                if(!Visible && shadow!=null){shadow.Dispose();shadow=null;}
                base.OnVisibleChanged(e);
            }
            protected override void Dispose(bool disposing){
                if(disposing && shadow!=null){shadow.Dispose();shadow=null;}
                base.Dispose(disposing);
            }
        }

        GraphicsPath Outline(Rectangle r,int radius){
            var path=new GraphicsPath();
            int d=Math.Min(Px(radius)*2,Math.Min(r.Width,r.Height));
            path.AddArc(r.Left,r.Top,d,d,180,90);
            path.AddArc(r.Right-d,r.Top,d,d,270,90);
            path.AddArc(r.Right-d,r.Bottom-d,d,d,0,90);
            path.AddArc(r.Left,r.Bottom-d,d,d,90,90);
            path.CloseFigure();
            return path;
        }

        // The menu keeps native keyboard, accessibility, submenus and click handling.
        // A non-activating, click-through layer immediately behind it supplies the soft edge.
        Bitmap ShadowImage(Size menu){
            int pad=Px(24),w=menu.Width+2*pad,h=menu.Height+2*pad;
            var image=new Bitmap(w,h,System.Drawing.Imaging.PixelFormat.Format32bppPArgb);
            var pixels=new int[w*h];
            double hw=menu.Width/(2*scale),hh=menu.Height/(2*scale);
            for(int y=0;y<h;y++){
                double dy=Math.Max(0,Math.Abs((y+.5-h*.5)/scale-5)-hh+12);
                for(int x=0;x<w;x++){
                    double dx=Math.Max(0,Math.Abs((x+.5-w*.5)/scale)-hw+12);
                    if(dx==0 && dy==0)continue;
                    double d=Math.Max(0,Math.Sqrt(dx*dx+dy*dy)-12);
                    int a=(int)((Dark?108:43)*Math.Exp(-d*d/106));
                    pixels[y*w+x]=a<<24;
                }
            }
            var bits=image.LockBits(new Rectangle(0,0,w,h),System.Drawing.Imaging.ImageLockMode.WriteOnly,image.PixelFormat);
            Marshal.Copy(pixels,0,bits.Scan0,pixels.Length);image.UnlockBits(bits);
            return image;
        }
        sealed class Shadow : NativeWindow,IDisposable {
            [StructLayout(LayoutKind.Sequential,Pack=1)]
            struct Blend { public byte op,flags,alpha,format; }
            [DllImport("user32.dll")]static extern bool UpdateLayeredWindow(IntPtr h,IntPtr dest,ref Point p,ref Size s,IntPtr dc,ref Point src,uint key,ref Blend blend,int flags);
            [DllImport("user32.dll")]static extern bool SetWindowPos(IntPtr h,IntPtr after,int x,int y,int w,int ht,int flags);
            [DllImport("gdi32.dll")]static extern IntPtr CreateCompatibleDC(IntPtr h);
            [DllImport("gdi32.dll")]static extern IntPtr SelectObject(IntPtr dc,IntPtr h);
            [DllImport("gdi32.dll")]static extern bool DeleteObject(IntPtr h);
            [DllImport("gdi32.dll")]static extern bool DeleteDC(IntPtr h);
            readonly TrayMenu ui;
            Size cached;
            public Shadow(TrayMenu u){
                ui=u;
                CreateHandle(new CreateParams{Style=unchecked((int)0x80000000),ExStyle=0x080800A0});
            }
            public void Place(Menu m){
                int pad=ui.Px(24);
                var p=new Point(m.Left-pad,m.Top-pad);
                if(cached!=m.Size){
                    using(var bitmap=ui.ShadowImage(m.Size)){
                        var dc=CreateCompatibleDC(IntPtr.Zero);
                        var handle=bitmap.GetHbitmap(Color.FromArgb(0));
                        var prev=SelectObject(dc,handle);
                        try{
                            var blend=new Blend{alpha=255,format=1};
                            var src=Point.Empty;var size=bitmap.Size;
                            if(!UpdateLayeredWindow(Handle,IntPtr.Zero,ref p,ref size,dc,ref src,0,ref blend,2))return;
                            cached=m.Size;
                        }finally{SelectObject(dc,prev);DeleteObject(handle);DeleteDC(dc);}
                    }
                }
                SetWindowPos(Handle,m.Handle,p.X,p.Y,0,0,0x51);
            }
            public void Dispose(){if(Handle!=IntPtr.Zero)DestroyHandle();}
        }

        public Bitmap CaptureMenu(ToolStrip menu){
            int pad=Px(24);
            using(var content=new Bitmap(menu.Width,menu.Height))
            using(var shadow=ShadowImage(menu.Size)){
                menu.DrawToBitmap(content,menu.ClientRectangle);
                var shot=new Bitmap(shadow.Width,shadow.Height);
                using(var g=Graphics.FromImage(shot))
                using(var shape=Outline(new Rectangle(new Point(pad,pad),menu.Size),12))
                using(var fill=new TextureBrush(content)){
                    g.Clear(Tone("F3F2F1","393939"));
                    g.DrawImageUnscaled(shadow,0,0);
                    fill.TranslateTransform(pad,pad);
                    g.SmoothingMode=SmoothingMode.AntiAlias;
                    g.FillPath(fill,shape);
                }
                return shot;
            }
        }

        public readonly ContextMenuStrip Root;
        public event Action<string> Command;
        public event Action Refresh;
        public Icon Logo;
        public int FixedDpi;
        public string Theme="system";
        public bool Dark {get;private set;}
        readonly Dictionary<string,Row> rows=new Dictionary<string,Row>();
        readonly List<Menu> menus=new List<Menu>();
        readonly List<string> companionRowKeys=new List<string>();
        readonly List<ToolStripItem> companionRootItems=new List<ToolStripItem>();
        Menu companionMenu;
        CompanionConfig companions;
        Snapshot data=new Snapshot();
        float scale;
        Font body,small,latin;
        Color ink,quiet,line,surface,paper,sand,warm,clay,red,amber,dim,primary;
        static Color Hex(string s){return ColorTranslator.FromHtml("#"+s);}
        Color Tone(string light,string dark){return Hex(Dark?dark:light);}
        int Px(float n){return (int)Math.Round(n*scale);}
        Rectangle Rect(float x,float y,float w,float h){return new Rectangle(Px(x),Px(y),Px(x+w)-Px(x),Px(y+h)-Px(y));}
        Menu NewMenu(){var menu=new Menu(this);menus.Add(menu);return menu;}
        Row Add(ContextMenuStrip menu,string id,string text,bool isStatus=false){
            var r=new Row(this,id,text,isStatus);rows.Add(id,r);menu.Items.Add(r);return r;
        }
        Menu Sub(string key,string text) {
            var m=NewMenu();Add(Root,key,text).DropDown=m;return m;
        }
        static void Rule(ContextMenuStrip m){m.Items.Add(new ToolStripSeparator{AutoSize=false});}
        public TrayMenu(bool demo) {
            Root=NewMenu();
            Add(Root,"gateway","GemLatch 本地网关",true);
            Add(Root,"tunnel","ngrok 公网隧道",true);
            Add(Root,"remote","Desktop Commander Remote",true);
            var home=Sub("home","家里电脑");
            rows["home"].Available=false;
            Add(home,"home:review","FileBrowser 审片台");
            Add(home,"home:hapi","HAPI (Codex)");
            Rule(home);
            Add(home,"home:code","VS Code 远程开发");
            Add(home,"home:ssh","SSH 终端");
            Rule(home);
            Add(home,"home:projects","项目文件");
            Add(home,"home:videos","AI 视频素材");
            Add(home,"home:output","ComfyUI 产出");
            Rule(Root);
            Add(Root,"group","网关与隧道");
            Add(Root,"dc","Remote");
            var restart=Sub("restart","重启服务");
            Add(restart,"groupRestart","网关与隧道");
            Add(restart,"dcRestart","Desktop Commander Remote");
            Rule(Root);
            Add(Root,"panel","打开 ngrok 面板");
            Add(Root,"public","复制公网地址");
            Add(Root,"private","复制私密 MCP 地址").ToolTipText="地址含密钥，请妥善保管";
            Rule(Root);
            Add(Root,"refresh","刷新状态");
            var files=Sub("files","文件夹与日志");
            Add(files,"workspace","打开工作区文件夹");
            Add(files,"repo","打开 GemLatch 文件夹");
            Rule(files);
            Add(files,"log","查看托盘日志");
            Add(files,"dcLog","查看 Remote 日志");
            var opts=Sub("options","托盘设置");
            Add(opts,"system","跟随系统");Add(opts,"light","浅色模式");Add(opts,"dark","深色模式");
            Rule(opts);Add(opts,"login","登录时启动托盘");Add(opts,"reload","重新加载配置");
            Rule(opts);
            Add(opts,"guardPair","守护网关与隧道").ToolTipText="仅本次托盘会话，手动停止后暂停守护";
            Add(opts,"guardRemote","守护 Remote").ToolTipText="仅本次托盘会话，不更改登录启动设置";
            Rule(opts);
            Add(opts,"installed","当前版本").Enabled=false;
            Add(opts,"autohot","空闲时自动热更新");
            Add(opts,"rescan","检查更新").Available=false;
            Add(opts,"update","检查更新");
            Rule(Root);
            if(demo)Add(Root,"sample","预览 · 切换模拟状态");
            Add(Root,"exit","退出托盘").Hint="服务继续运行";
            Root.Opening+=(s,e)=>{
                singleClick.Stop();
                Prepare();if(Refresh!=null)Refresh();
            };
            Prepare();
        }

        public void ConfigureHome(string projects,string videos,string output) {
            rows["home"].Available=!String.IsNullOrEmpty(projects);
            rows["home:projects"].Text="项目文件"+(String.IsNullOrEmpty(projects)?"":"  "+projects);
            rows["home:videos"].Text="AI 视频素材"+(String.IsNullOrEmpty(videos)?"":"  "+videos);
            rows["home:output"].Text="ComfyUI 产出"+(String.IsNullOrEmpty(output)?"":"  "+output);
            Prepare();
        }

        public void ConfigureCompanions(CompanionConfig config) {
            foreach(var item in companionRootItems){
                Root.Items.Remove(item);
                item.Dispose();
            }
            companionRootItems.Clear();
            if(companionMenu!=null){
                menus.Remove(companionMenu);
                companionMenu.Dispose();
                companionMenu=null;
            }
            foreach(var key in companionRowKeys)rows.Remove(key);
            companionRowKeys.Clear();
            companions=config;
            if(config!=null){
                int insertAt=Root.Items.IndexOf(rows["remote"])+1;
                if(config.Services!=null){
                    foreach(var svc in config.Services){
                        if(svc==null || String.IsNullOrWhiteSpace(svc.Id) || String.IsNullOrWhiteSpace(svc.Name))continue;
                        string statusKey="companion:status:"+svc.Id;
                        if(rows.ContainsKey(statusKey))continue;
                        var r=new Row(this,statusKey,svc.Name,true);
                        rows.Add(statusKey,r);
                        companionRowKeys.Add(statusKey);
                        companionRootItems.Add(r);
                        Root.Items.Insert(insertAt++,r);
                    }
                }
                var sub=NewMenu();
                bool anySection=false;
                if(config.Services!=null){
                    bool addedOpen=false;
                    foreach(var svc in config.Services){
                        if(svc==null || !svc.CanOpen || String.IsNullOrWhiteSpace(svc.Id))continue;
                        string key="companion:open:"+svc.Id;
                        if(rows.ContainsKey(key))continue;
                        string label=String.IsNullOrWhiteSpace(svc.OpenLabel)?"打开 "+svc.Name:svc.OpenLabel;
                        Add(sub,key,label);
                        companionRowKeys.Add(key);
                        addedOpen=true;
                    }
                    if(addedOpen)anySection=true;
                    bool addedRestart=false;
                    foreach(var svc in config.Services){
                        if(svc==null || !svc.CanRestart || String.IsNullOrWhiteSpace(svc.Id))continue;
                        string key="companion:restart:"+svc.Id;
                        if(rows.ContainsKey(key))continue;
                        if(!addedRestart && anySection)Rule(sub);
                        string label=String.IsNullOrWhiteSpace(svc.RestartLabel)?"重启 "+svc.Name:svc.RestartLabel;
                        Add(sub,key,label);
                        companionRowKeys.Add(key);
                        addedRestart=true;
                    }
                    if(addedRestart)anySection=true;
                }
                if(config.Tasks!=null && config.Tasks.Count>0){
                    bool addedTask=false;
                    foreach(var task in config.Tasks){
                        if(task==null || String.IsNullOrWhiteSpace(task.Id) || String.IsNullOrWhiteSpace(task.Label))continue;
                        string taskKey="companion:task:"+task.Id;
                        if(rows.ContainsKey(taskKey))continue;
                        if(!addedTask && anySection)Rule(sub);
                        Add(sub,taskKey,task.Label);
                        companionRowKeys.Add(taskKey);
                        addedTask=true;
                        if(task.HasLog){
                            string logKey="companion:log:"+task.Id;
                            if(!rows.ContainsKey(logKey)){
                                string logLabel=String.IsNullOrWhiteSpace(task.LogLabel)?"查看 "+task.Label+" 日志":task.LogLabel;
                                Add(sub,logKey,logLabel);
                                companionRowKeys.Add(logKey);
                            }
                        }
                    }
                    if(addedTask)anySection=true;
                }
                if(config.Folders!=null && config.Folders.Count>0){
                    bool addedFolder=false;
                    foreach(var folder in config.Folders){
                        if(folder==null || String.IsNullOrWhiteSpace(folder.Id) || String.IsNullOrWhiteSpace(folder.Label))continue;
                        string folderKey="companion:folder:"+folder.Id;
                        if(rows.ContainsKey(folderKey))continue;
                        if(!addedFolder && anySection)Rule(sub);
                        Add(sub,folderKey,folder.Label);
                        companionRowKeys.Add(folderKey);
                        addedFolder=true;
                    }
                }
                if(sub.Items.Count>0){
                    companionMenu=sub;
                    string menuTitle=String.IsNullOrWhiteSpace(config.MenuTitle)?"扩展服务与工具":config.MenuTitle;
                    var parentRow=new Row(this,"companionMenu",menuTitle);
                    parentRow.DropDown=sub;
                    rows.Add("companionMenu",parentRow);
                    companionRowKeys.Add("companionMenu");
                    companionRootItems.Add(parentRow);
                    int refreshIndex=Root.Items.IndexOf(rows["refresh"]);
                    Root.Items.Insert(refreshIndex,parentRow);
                }else{
                    menus.Remove(sub);
                    sub.Dispose();
                }
            }
            Prepare();
        }

        public void Prepare() {
            Dark=Theme=="dark" || (Theme=="system" && Object.Equals(Registry.GetValue(
                @"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize","AppsUseLightTheme",1),0));
            ink=Tone("202124","F4F4F5");quiet=Tone("5F6368","C0C3C8");line=Tone("D6E1F4","444950");
            surface=Tone("FFFFFF","252629");paper=surface;sand=Tone("EFF3F9","363A40");
            warm=Tone("E1EBFB","414B59");clay=Tone("0858D9","82B7FF");primary=Tone("125FD8","488BEA");
            red=Tone("B53129","FF958B");amber=Tone("976000","FFD074");dim=Tone("888B90","93959A");
            float next=(FixedDpi>0?FixedDpi:Dpi())/96f;
            if(scale!=next) {
                scale=next;
                FreeFonts();
                body=Face("Microsoft YaHei UI",12.5f);
                small=Face("Microsoft YaHei UI",12);
                latin=Face("Segoe UI",13);
            }
            int remoteWidth,statusWidth,taskHintWidth;
            using(var dc=Graphics.FromHwnd(IntPtr.Zero)){
                remoteWidth=Measure(dc,rows["remote"].Text,latin);
                statusWidth=Measure(dc,Snapshot.Label("unverified"),small);
                taskHintWidth=Measure(dc,"88:88",small);
                foreach(var m in menus) {
                    m.SuspendLayout();
                    int width=m==Root?Math.Max(Px(306),remoteWidth+statusWidth+Px(82)):
                        m==rows["restart"].DropDown?Math.Max(Px(240),remoteWidth+Px(72)):
                        m==rows["options"].DropDown?Px(280):m==rows["home"].DropDown?Px(276):Px(208);
                    foreach(ToolStripItem item in m.Items){
                        var r=item as Row;
                        if(r==null)continue;
                        Font lf=r.Name=="remote" || r.Name=="dcRestart"?latin:body;
                        int lw=Measure(dc,r.Text,lf);
                        int hw=0;
                        if(r.Status || r.Name.StartsWith("home:"))hw=statusWidth;
                        else if(r.Name.StartsWith("companion:task:"))hw=taskHintWidth;
                        if(!String.IsNullOrEmpty(r.Hint))hw=Math.Max(hw,Measure(dc,r.Hint,small));
                        int right=r.HasDropDownItems?Px(47):Px(20);
                        int reserve=hw>0?hw+Px(14):0;
                        width=Math.Max(width,Px(48)+lw+reserve+right+Px(4));
                    }
                    m.MinimumSize=new Size(width,0);m.BackColor=surface;m.ForeColor=ink;m.Font=body;
                    m.Padding=new Padding(0,Px(12),0,Px(12));
                    foreach(ToolStripItem item in m.Items){
                        item.Margin=Padding.Empty;
                        item.Size=new Size(width,Px(item is Row?28:17));
                    }
                    m.ResumeLayout(true);m.PerformLayout();m.Round();
                }
            }
            Update(data);
        }

        const TextFormatFlags LayoutFlags=TextFormatFlags.NoPadding|TextFormatFlags.NoPrefix|TextFormatFlags.SingleLine;
        static int Measure(IDeviceContext dc,string text,Font font){
            return TextRenderer.MeasureText(dc,text,font,Size.Empty,LayoutFlags).Width;
        }
        Font Face(string name,float size){return new Font(name,size*scale,FontStyle.Regular,GraphicsUnit.Pixel);}
        void FreeFonts(){foreach(var f in new[]{body,small,latin})if(f!=null)f.Dispose();}
        public void Dispose(){
            singleClick.Dispose();
            if(owner!=null){
                SystemEvents.PowerModeChanged-=OnPower;
                NetworkChange.NetworkAvailabilityChanged-=OnAvailability;
                owner.MouseDown-=TrayDown;owner.MouseClick-=TrayClick;owner.MouseDoubleClick-=TrayDoubleClick;
            }
            foreach(var m in menus)m.Dispose();
            FreeFonts();
        }

        void Status(string id,string state,string hint,string tip){
            Row r=rows[id];r.State=state;r.Hint=hint;r.ToolTipText=tip;
            r.AccessibleName=r.Text+"，"+hint+"，"+tip;
        }
        void ActionRow(string id,bool on,string busy,bool known){
            Row r=rows[id];string target=id=="group"?"网关与隧道":" Remote";
            r.Enabled=known && busy=="";
            rows[id+"Restart"].Enabled=r.Enabled;
            r.ActionKey=id+(on?"Stop":"Start");
            r.Text=(busy=="restart"?"正在重启":busy=="start"?"正在启动":busy=="stop"?"正在停止":on?"停止":"启动")+target;
            r.AccessibleName=r.Text;
        }
        public void Update(Snapshot s){
            data=s;
            rows["guardPair"].Checked=s.GuardPair;
            rows["guardRemote"].Checked=s.GuardRemote;
            rows["guardPair"].Enabled=s.Operation=="" && (s.GuardPair || s.Gateway=="online");
            rows["guardRemote"].Enabled=s.RemoteOperation=="" && (s.GuardRemote || s.Remote=="online");
            foreach(var key in new[]{"guardPair","guardRemote"})
                rows[key].Hint=rows[key].Checked?"本次已开启":"未开启";
            rows["installed"].Hint=s.InstalledTag!=""?s.InstalledTag:(s.Version==""?"待检测":"v"+s.Version);
            rows["options"].Hint=s.UpdateSummary;
            rows["rescan"].Available=!s.UpdateBusy && s.LatestTag!="";
            rows["update"].Text=s.UpdateLabel;
            rows["update"].Hint=s.UpdateHint;
            rows["update"].AccessibleName=s.UpdateLabel+" "+s.UpdateHint;
            rows["options"].AccessibleName="托盘设置 "+s.UpdateSummary;
            rows["update"].Enabled=!s.UpdateBusy;
            rows["autohot"].Checked=s.AutoHot;
            rows["autohot"].Hint=s.AutoHot?"已开启":"已关闭";
            rows["autohot"].Enabled=!s.UpdateBusy;
            rows["autohot"].ToolTipText="仅热更新入口在线时自动安装，切换失败恢复原版本";
            var home=s.HomeState;
            Status("home",home=="local"?"unknown":home,Snapshot.HomeLabel(home),
                "Tailscale 设备可达性，不代表各应用均已启动");
            foreach(var key in new[]{"review","hapi","code","ssh","projects","videos","output"}){
                string value;
                if(!s.HomeServices.TryGetValue(key,out value))value="checking";
                if(home!="online")value=home;
                string marker=value=="missing" || value=="folder" || value=="blocked"?"error":
                    value=="local"?"unknown":value;
                string help=key=="code"?"检查 VS Code、Remote-SSH、免密登录及远端目录":
                    key=="ssh"?"检查公钥免密登录":key=="review" || key=="hapi"?"检查 HTTPS 应用入口页面":"检查共享盘映射和根目录";
                Status("home:"+key,marker,Snapshot.HomeServiceLabel(key,value),help);
            }
            rows["refresh"].Hint=s.Refreshing?"刷新中":s.Stamp;
            Status("gateway",s.Gateway,s.GatewayText,"127.0.0.1:"+s.Port+(s.Tools>0?"  ·  "+s.Tools+" 个工具  ·  v"+s.Version:""));
            Status("tunnel",s.Tunnel,Snapshot.Label(s.Tunnel),"ngrok 本地会话与指向网关的 HTTPS 隧道");
            Status("remote",s.Remote,Snapshot.Label(s.Remote),"Remote 进程数 "+s.Processes+"，连接依据本次设备会话日志");
            if(companions!=null){
                if(companions.Services!=null){
                    foreach(var svc in companions.Services){
                        if(svc==null || String.IsNullOrWhiteSpace(svc.Id))continue;
                        string key="companion:status:"+svc.Id;
                        if(!rows.ContainsKey(key))continue;
                        string st;
                        if(s.CompanionStates==null || !s.CompanionStates.TryGetValue(svc.Id,out st) || String.IsNullOrEmpty(st))st="checking";
                        string tip=String.IsNullOrWhiteSpace(svc.Tooltip)?svc.Name:svc.Tooltip;
                        Status(key,st,Snapshot.ServiceLabel(st),tip);
                    }
                }
                if(companions.Tasks!=null){
                    foreach(var task in companions.Tasks){
                        if(task==null || String.IsNullOrWhiteSpace(task.Id))continue;
                        string key="companion:task:"+task.Id;
                        if(!rows.ContainsKey(key))continue;
                        string hint;
                        if(s.CompanionHints==null || !s.CompanionHints.TryGetValue(task.Id,out hint))hint="";
                        rows[key].Hint=hint??"";
                    }
                }
            }
            ActionRow("group",s.Gateway!="off" || s.Tunnel!="off",s.Operation,s.Gateway!="checking" && s.Gateway!="unknown");
            ActionRow("dc",s.Remote!="off",s.RemoteOperation,s.Remote!="checking" && s.Remote!="unknown");
            rows["restart"].Enabled=rows["dc"].Enabled || rows["group"].Enabled;
            rows["private"].Enabled=s.CanCopy;
            rows["private"].Hint=s.CanCopy?"含密钥":"未就绪";
            rows["public"].Enabled=s.Tunnel=="online";
            rows["public"].Hint=s.Tunnel=="online"?"":"暂无地址";
            rows["panel"].ToolTipText="127.0.0.1:"+s.ApiPort;
            rows["refresh"].ToolTipText=String.IsNullOrEmpty(s.Stamp)?"立即刷新":"上次检测 "+s.Stamp;
            var login=rows["login"];
            login.Enabled=!s.LoginBusy;
            login.Hint=String.IsNullOrEmpty(s.LoginHint)?(s.Login?"已开启":"已关闭"):s.LoginHint;
            login.Checked=s.Login;
            login.AccessibleName=login.Text+" "+login.Hint;
            login.ToolTipText="首次开启会为当前用户创建登录任务，不改变网关、隧道或 Remote 的启动设置。";
            foreach(var mode in new[]{"system","light","dark"})rows[mode].Checked=Theme==mode;
            rows["dcLog"].Enabled=s.HasLog;
            foreach(var m in menus)m.Invalidate();
        }

        void Box(Graphics g,Rectangle r,int radius,Color fill,Color border){
            float d=Math.Min(Px(radius)*2,r.Height-1);
            using(var p=new GraphicsPath())using(var b=new SolidBrush(fill))using(var edge=new Pen(border)){
                p.AddArc(r.Left,r.Top,d,d,180,90);p.AddArc(r.Right-1-d,r.Top,d,d,270,90);
                p.AddArc(r.Right-1-d,r.Bottom-1-d,d,d,0,90);p.AddArc(r.Left,r.Bottom-1-d,d,d,90,90);
                p.CloseFigure();g.FillPath(b,p);if(fill!=border)g.DrawPath(edge,p);
            }
        }
        static void Text(Graphics g,string text,Font font,Rectangle bounds,Color color,StringAlignment align=StringAlignment.Near){
            if(String.IsNullOrEmpty(text))return;
            TextFormatFlags flags=LayoutFlags|
                TextFormatFlags.VerticalCenter|TextFormatFlags.EndEllipsis|TextFormatFlags.PreserveGraphicsClipping;
            if(align==StringAlignment.Far)flags|=TextFormatFlags.Right;
            if(align==StringAlignment.Center)flags|=TextFormatFlags.HorizontalCenter;
            TextRenderer.DrawText(g,text,font,bounds,color,flags);
        }
        void Indicator(Graphics g,Row row,float cx,float cy){
            string state=row.State;
            bool selected=row.Checked || state=="online",bad=state=="lost" || state=="error";
            bool unknown=state=="unknown" || state=="unverified";
            bool pending=state!="" && !selected && !bad && !unknown && state!="off";
            Color color=selected?clay:bad?red:pending || unknown?amber:quiet;
            using(var p=new Pen(color,1.5f*scale)){
                var circle=Rect(cx-6.25f,cy-6.25f,12.5f,12.5f);
                if(pending){
                    p.StartCap=p.EndCap=LineCap.Round;
                    g.DrawArc(p,circle,-80,268);
                }else{
                    g.DrawEllipse(p,circle);
                    if(selected){
                        using(var b=new SolidBrush(color))g.FillEllipse(b,Rect(cx-3.4f,cy-3.4f,6.8f,6.8f));
                    }else if(bad || unknown){
                        float x=cx*scale,y=cy*scale;
                        p.Width=1.35f*scale;p.StartCap=p.EndCap=LineCap.Round;
                        if(bad)g.DrawLine(p,x,y-3*scale,x,y+.35f*scale);
                        else {
                            g.DrawBezier(p,x-1.7f*scale,y-1.8f*scale,x-1.5f*scale,y-4.3f*scale,
                                x+1.8f*scale,y-4.1f*scale,x+1.8f*scale,y-2*scale);
                            g.DrawBezier(p,x+1.8f*scale,y-2*scale,x+1.8f*scale,y-.65f*scale,
                                x,y-.45f*scale,x,y+.45f*scale);
                        }
                        using(var b=new SolidBrush(color))g.FillEllipse(b,x-.85f*scale,y+2*scale,1.7f*scale,1.7f*scale);
                    }
                }
            }
        }
        void PaintRow(Row r,Graphics g){
            g.SmoothingMode=SmoothingMode.AntiAlias;
            int w=(int)Math.Round(r.Width/scale),h=(int)Math.Round(r.Height/scale);
            var menu=(Menu)r.Owner;
            if(r.Enabled && (menu.Hover!=null?menu.Hover==r:r.Selected || r.HasDropDownItems && r.DropDown.Visible)){
                Color fill=r.Pressed?warm:sand;
                Box(g,Rect(5,0,w-10,h),6,fill,fill);
            }
            if(r.Status || r.Name=="home" || r.Name.StartsWith("home:") || r.Name=="system" || r.Name=="light" || r.Name=="dark")Indicator(g,r,28,h/2f);
            using(var pen=new Pen(quiet,1.6f*scale)){
                if(r.HasDropDownItems){
                    int cx=Px(w-27),cy=r.Height/2;
                    pen.Color=r.Enabled?quiet:dim;
                    g.DrawLines(pen,new[]{new Point(cx-Px(2),cy-Px(3.5f)),new Point(cx+Px(1.5f),cy),new Point(cx-Px(2),cy+Px(3.5f))});
                }
                if((r.Name=="login" || r.Name=="guardPair" || r.Name=="guardRemote" || r.Name=="autohot") && r.Checked){
                    g.DrawLines(pen,new[]{new Point(Px(23),Px(14)),new Point(Px(26),Px(17)),new Point(Px(33),Px(10))});
                }
            }
            Color fg=r.Enabled || r.Status?ink:dim;
            Color hintColor=r.Status || r.Enabled?quiet:dim;
            if((r.Status || r.Name=="home" || r.Name.StartsWith("home:")) && r.State!="online" && r.State!="off")
                hintColor=r.State=="lost" || r.State=="error"?red:amber;
            int right=r.HasDropDownItems?47:20;
            int reserve=String.IsNullOrEmpty(r.Hint)?0:(int)Math.Ceiling(Measure(g,r.Hint,small)/scale)+10;
            Font labelFont=r.Name=="remote" || r.Name=="dcRestart"?latin:body;
            var labelBounds=Rect(48,0,w-48-right-reserve,h);
            if(FixedDpi>0 && Measure(g,r.Text,labelFont)>labelBounds.Width)
                throw new InvalidOperationException("Clipped label: "+r.Name+" at "+FixedDpi);
            Text(g,r.Text,labelFont,labelBounds,fg);
            if(reserve!=0)
                Text(g,r.Hint,small,Rect(w-right-reserve,0,reserve,h),hintColor,StringAlignment.Far);
        }

        sealed class PaperButton : Button {
            readonly TrayMenu ui;
            readonly bool primary;
            bool hover,down;
            internal PaperButton(TrayMenu u,bool main,string text){
                ui=u;primary=main;Text=text;Cursor=Cursors.Hand;DoubleBuffered=true;FlatStyle=FlatStyle.Flat;
                MouseEnter+=(s,e)=>{hover=true;Invalidate();};MouseLeave+=(s,e)=>{hover=down=false;Invalidate();};
                MouseDown+=(s,e)=>{down=true;Invalidate();};MouseUp+=(s,e)=>{down=false;Invalidate();};
            }
            protected override void OnPaint(PaintEventArgs e){
                var g=e.Graphics;g.SmoothingMode=SmoothingMode.AntiAlias;g.Clear(ui.paper);
                Color bg=primary?(hover?ui.clay:ui.primary):down?ui.line:hover?ui.sand:ui.paper;
                ui.Box(g,ClientRectangle,6,bg,Focused && ShowFocusCues?ui.ink:bg);
                TrayMenu.Text(g,Text,ui.body,ClientRectangle,primary?Color.White:ui.ink,StringAlignment.Center);
            }
        }
        public Form Dialog(string title,string message,string action){
            var f=new Form{Text="GemLatch",BackColor=paper,ForeColor=ink,AutoScaleMode=AutoScaleMode.None,
                FormBorderStyle=FormBorderStyle.FixedDialog,MaximizeBox=false,MinimizeBox=false,ShowIcon=false,
                StartPosition=FormStartPosition.CenterScreen,ClientSize=new Size(Px(450),Px(206))};
            f.HandleCreated+=(s,e)=>{
                int dark=Dark?1:0,caption=ColorTranslator.ToWin32(paper);
                DwmSetWindowAttribute(f.Handle,20,ref dark,4);DwmSetWindowAttribute(f.Handle,35,ref caption,4);
            };
            f.Paint+=(s,e)=>{
                using(var heading=new Font("Microsoft YaHei UI",19*scale,FontStyle.Bold,GraphicsUnit.Pixel))
                    Text(e.Graphics,title,heading,Rect(25,20,401,34),ink);
                using(var b=new SolidBrush(ink)) e.Graphics.DrawString(message,body,b,Rect(25,66,400,72),StringFormat.GenericTypographic);
            };
            var cancel=new PaperButton(this,false,"取消"){Bounds=Rect(235,146,80,36),DialogResult=DialogResult.Cancel};
            var ok=new PaperButton(this,true,action){Bounds=Rect(325,146,100,36),DialogResult=DialogResult.OK};
            f.Controls.Add(cancel);f.Controls.Add(ok);f.CancelButton=cancel;f.AcceptButton=cancel;
            return f;
        }
        public bool Confirm(string key){
            if (key=="update") {
                using(var f=Dialog(data.UpdateLabel+"？",data.HotReady?"保持隧道和 Remote 运行，等请求结束后切换网关。验证失败将恢复原版本。":"将校验安装包并重新启动托盘。工作区、授权和密钥会保留，网关与隧道保持关闭。","安装"))
                    return f.ShowDialog()==DialogResult.OK;
            }
            bool dc=key.StartsWith("dc"),stop=key.EndsWith("Stop");
            string verb=stop?"停止":"重启";
            string msg=dc?"现有远程会话会中断。本地网关与公网隧道保持运行。":
                stop?"本地网关与公网隧道将一起关闭，Gemini 将无法连接。\nDesktop Commander Remote 保持原状。":
                "本地网关与公网隧道将短暂中断。重启后，可能需要在 Gemini 中更新私密 MCP 地址。";
            using(var f=Dialog(verb+(dc?" Desktop Commander Remote？":"网关与隧道？"),msg,verb))
                return f.ShowDialog()==DialogResult.OK;
        }
    }
}
