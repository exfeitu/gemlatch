using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Windows.Forms;
using GemLatch;

// Built separately. No gateway, network, clipboard, scheduled task or PowerShell access.
static class Preview {
    static string[] names={"online","offline","starting","local","alert","unverified","lost"};
    static Snapshot Sample(int i){
        var s=new Snapshot{Stamp="14:32:08",Tools=9,Version="0.8.1",HasTask=true,Login=true,HasLog=true};
        s.Gateway=new[]{"online","off","starting","online","error","online","online"}[i];
        s.Tunnel=new[]{"online","off","starting","off","online","online","lost"}[i];
        s.Remote=new[]{"online","off","connecting","off","lost","unverified","error"}[i];
        s.Processes=s.Remote=="off"?0:2;
        s.CanCopy=s.Tunnel=="online" && s.Gateway=="online";
        if(i==2)s.Operation=s.RemoteOperation="start";
        return s;
    }
    static void PaintState(TrayMenu ui,Snapshot state,NotifyIcon notify){
        string name="gemlatch-"+state.Pair+"-"+state.RemoteIcon+".ico";
        using(var input=typeof(Preview).Assembly.GetManifestResourceStream(name)){
            if(input!=null) {
                var previous=ui.Logo;
                using(var source=new Icon(input,48,48))ui.Logo=(Icon)source.Clone();
                if(notify!=null)notify.Icon=ui.Logo;
                if(previous!=null)previous.Dispose();
            }
        }
        ui.Update(state);
    }
    static void Save(TrayMenu ui,Control c,string file){
        var m=c as ToolStrip;
        if(m!=null)foreach(ToolStripItem item in m.Items)
            if(!m.ClientRectangle.Contains(item.Bounds))throw new InvalidOperationException("Clipped menu item: "+item.Name);
        if(m!=null){
            using(var shot=ui.CaptureMenu(m))shot.Save(file,ImageFormat.Png);
            return;
        }
        using(var bmp=new Bitmap(c.Width,c.Height)){
            c.DrawToBitmap(bmp,new Rectangle(Point.Empty,bmp.Size));
            bmp.Save(file,ImageFormat.Png);
        }
    }
    static void Capture(TrayMenu ui,string dir){
        Directory.CreateDirectory(dir);
        foreach(int dpi in new[]{96,120,144,192}){
            foreach(string theme in new[]{"light","dark"}){
                ui.FixedDpi=dpi;ui.Theme=theme;ui.Prepare();
                var menu=ui.Root;
                menu.Size=menu.GetPreferredSize(Size.Empty);
                string prefix=Path.Combine(dir,theme+"-"+dpi+"-");
                for(int i=0;i<names.Length;i++){
                    PaintState(ui,Sample(i),null);
                    Save(ui,menu,prefix+names[i]+".png");
                }
                PaintState(ui,Sample(0),null);
                foreach(string sub in new[]{"options","files","restart"}){
                    var m=((ToolStripMenuItem)menu.Items[sub]).DropDown;
                    m.PerformLayout();m.Size=m.GetPreferredSize(Size.Empty);Save(ui,m,prefix+sub+".png");
                }
                using(var f=ui.Dialog("停止网关与隧道？","本地网关与公网隧道将一起关闭，Gemini 将无法连接。\nDesktop Commander Remote 保持原状。","停止")){
                    f.StartPosition=FormStartPosition.Manual;f.Location=new Point(-10000,-10000);f.Show();Application.DoEvents();Save(ui,f,prefix+"confirm.png");
                }
            }
        }
    }
    [STAThread] static void Main(string[] args){
        TrayMenu.EnableDpi();
        bool capture=args.Length==2 && args[0]=="--capture";
        using(var ui=new TrayMenu(!capture))
        using(var notify=new NotifyIcon()){
            if(capture){Capture(ui,args[1]);return;}
            int index=0;
            var state=Sample(index);
            Action paint=()=>{PaintState(ui,state,notify);notify.Text="预览 · "+state.Tip;};
            ui.Attach(notify);
            Point anchor=Cursor.Position;
            ui.Root.Opened+=(s,e)=>anchor=ui.Root.Location;
            // Demo interactions stay in the mock menu without posting real notifications.
            Action<string> explain=text=>{
                ui.Root.Items["sample"].Text=text;
                ui.Root.Show(anchor);
            };
            ui.Command+=key=>{
                ui.Root.Items["sample"].Text="预览 · 切换模拟状态";
                if(key=="exit"){Application.ExitThread();return;}
                if(key=="sample")state=Sample(index=(index+1)%names.Length);
                else if(key=="dark" || key=="light" || key=="system"){ui.Theme=key;ui.Prepare();}
                else if(key=="login")state.Login=!state.Login;
                else if(key.StartsWith("group") || key.StartsWith("dc") && key!="dcLog"){
                    if(!key.EndsWith("Start") && !ui.Confirm(key))return;
                    string next=key.EndsWith("Stop")?"off":"online";
                    if(key.StartsWith("group"))state.Gateway=state.Tunnel=next;
                    else {state.Remote=next;state.Processes=next=="off"?0:2;}
                    state.CanCopy=state.Gateway=="online" && state.Tunnel=="online";
                }else if(key=="refresh")state.Stamp=DateTime.Now.ToString("HH:mm:ss");
                else {explain("仅预览 · 未执行操作");return;}
                paint();
                ui.Root.Show(anchor);
            };
            paint();notify.Visible=true;
            ui.ActivatePanel+=()=>explain("已识别双击 · 仅预览");
            var timer=new Timer{Interval=200};
            timer.Tick+=(s,e)=>{timer.Stop();ui.Root.Show(Cursor.Position,ToolStripDropDownDirection.AboveLeft);};
            timer.Start();Application.Run();timer.Dispose();
        }
    }
}
