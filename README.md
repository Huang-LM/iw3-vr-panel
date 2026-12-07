# iw3 VR Panel：在 Quest 里把电脑上的任何 2D 画面实时变成 3D

这是一个 Windows 小工具。它把电脑屏幕上正在播放的 2D 视频（网页、播放器、游戏都可以）**实时**转换成左右 3D（SBS），再通过 **Virtual Desktop** 投到 Quest 等头显里看。

转换本身由 [nunif / iw3](https://github.com/nagadomi/nunif)（作者 nagadomi）完成：AI 模型先估出每一帧的深度，再生成左右眼画面。本仓库在 iw3 外面加了这些东西：

- 一个**可视化控制面板**：选模型、选显示器、调 3D 强度，并显示实时帧数和报错
- **一键启动**：3D 窗口会自动去掉边框，铺满另一块显示器
- **托盘图标和全局快捷键**：戴着头显也能开关 3D、切换模型
- 调好的默认参数：1440p 不降采样、Full SBS 拉伸到窗口、60 帧输出
- **安装脚本**，以及高清模型的下载脚本

![控制面板](docs/panel.png)

## 需要什么

| | |
|---|---|
| 系统 | Windows 10 / 11 |
| 显卡 | 推荐 NVIDIA 显卡（RTX 30 系或更新）。其它显卡也能运行，但会明显更慢 |
| 显示器 | **最好有两块**：一块播放视频，另一块放 3D 窗口（只有一块也能用，见下文） |
| 头显 | Quest 或其它能运行 [Virtual Desktop](https://www.vrdesktop.net/) 的头显 |
| 磁盘 | 约 10 GB（Python、PyTorch 和模型） |

## 安装

1. 下载本仓库（点右上角 **Code → Download ZIP** 后解压，或者 `git clone`）。建议放在路径里**没有空格和中文**的位置，比如 `D:\iw3-vr-panel`。
2. 双击 **`install.bat`**。它会做三件事：
   - 下载 [nunif-windows](https://github.com/nagadomi/nunif/releases) 安装包，解压到 `nunif-windows\`
   - 自动安装 Python 和 PyTorch（要下几个 GB，可能需要较长时间）
   - 在桌面上创建「3D 控制面板」快捷方式
3. （可选）双击 **`下载高清模型.bat`**，下载更清晰的模型（见下面的「模型」一节）。

> 如果启动时提示缺少 `VCRUNTIME140.dll` 之类的文件，请安装微软的 [Visual C++ 运行库](https://aka.ms/vs/17/release/vc_redist.x64.exe)。

## 使用

### 两块显示器（推荐）

1. 在**副显示器**上全屏播放视频。
2. 打开「3D 控制面板」，在「视频所在的显示器」一栏选中副显示器，然后点 **开始 3D**。
   第一次使用某个模型时需要先下载、加载，要等一会儿。
3. 3D 窗口会自动铺满**主显示器**。
4. 戴上 Quest，打开 Virtual Desktop，然后切换到 3D 模式：
   1. 用手柄指向屏幕外面，按一下扳机，打开桌面工具栏（Desktop Toolbar）
   2. 选择 **3D Side-by-Side**
   3. 选择 **Half SBS**（也可能叫 *Anamorphic*）
   4. 如果 VD 里显示的是整个桌面，切到主显示器那一屏
5. 不看了：点面板上的 **停止**，或按快捷键，或双击 `停止3D投屏.bat`。

### 只有一块显示器

iw3 不能抓取它自己所在的屏幕，否则会出现画中画套娃。所以只有一块显示器时，有两个办法：

- 用 Virtual Desktop 或显卡驱动**添加一块虚拟显示器**，再按上面两块显示器的方法使用；
- 或者装一个虚拟显示器驱动，比如 [Virtual Display Driver](https://github.com/VirtualDrivers/Virtual-Display-Driver)。

### 快捷键

| 快捷键 | 作用 |
|---|---|
| `Ctrl+Alt+3` | 开始或停止 3D |
| `Ctrl+Alt+M` | 切换到下一个模型 |
| `Ctrl+Alt+P` | 显示控制面板 |

如果某个快捷键已经被其它软件占用，面板会自动改用备用组合键（例如 `Ctrl+Alt+4`、`Ctrl+Alt+5`）。实际生效的按键以面板底部的显示为准。

关闭面板窗口不会退出，它会缩到托盘里。要彻底退出，请在托盘图标上点右键，选择「退出」。

## 模型

下面的帧数是在 RTX 5090、1440p、Full SBS 设置下实测的，仅供参考。显卡越弱，帧数越低。

| 面板名称 | 模型 | 帧数 | 说明 | 获取方式 |
|---|---|---|---|---|
| 流畅 | Any_V2_S | ~48 | 最快，细节最少 | 首次使用时自动下载 |
| 推荐 | Distill_Any_B | ~45 | 深度边缘更锐利，速度和 S 差不多 | 需要运行 `下载高清模型.bat` |
| 清晰 | Any_V2_B | ~44 | | 需要运行 `下载高清模型.bat` |
| 超清 | Any_V2_L | ~26 | 细节最多，适合 24/25 帧的电影 | 需要运行 `下载高清模型.bat` |
| 超清·锐 | Distill_Any_L | ~26 | | 需要运行 `下载高清模型.bat` |
| 防闪烁 | VDA_Stream_S | ~20 | 视频专用模型，相邻帧之间的深度更稳定 | 首次使用时自动下载 |

还没下载的模型在面板里显示为灰色。运行 `下载高清模型.bat` 之后，它们会自动变成可选。

**⚠️ 许可证**：Depth Anything V2 的 Base/Large 和 Distill-Any-Depth 的 Base/Large 权重使用 **CC BY-NC 4.0** 许可，**只能用于非商业用途**。所以 iw3 不会自动下载它们，下载脚本也会先请你确认。

## 常见问题

- **点开始后报错，或者很久都没反应**：点面板底部的「打开日志」查看 iw3 的输出。第一次使用某个模型时需要下载，要多等一会儿。
- **画面卡顿**：换一个更快的模型（流畅或推荐），或者把视频本身的分辨率调低。
- **3D 效果太强，看着累眼**：把面板里的「3D 强度」滑块往左拉。
- **3D 窗口出现在了错误的屏幕上**：3D 窗口总是会放在「视频所在显示器」以外的那块屏幕上。请确认面板里选中的是正在播放视频的那块显示器。
- **不是 NVIDIA 显卡**：面板会自动改用通用的截屏方式（`wc_mp`），能正常运行，但速度会慢一些。

## 文件说明

| 文件 | 作用 |
|---|---|
| `install.bat` / `install.ps1` | 安装 nunif/iw3，创建桌面快捷方式 |
| `3D控制面板.bat` | 打开控制面板（`iw3-3d-panel.ps1`，WPF 界面） |
| `停止3D投屏.bat` | 关闭所有 3D 窗口 |
| `下载高清模型.bat` / `download-models.ps1` | 下载许可证为非商业用途的高清模型 |
| `iw3-3d-launch.ps1` | 启动器：启动 iw3，等待 3D 窗口出现，然后把它变成无边框并铺满屏幕 |
| `iw3-desktop-vd.bat` | 实际调用 `python -m iw3.desktop` 的启动参数 |

如果你已经装过 nunif-windows，也可以不运行 `install.bat`，直接把除它以外的文件复制到 nunif-windows 文件夹里使用。

## 致谢

- [nunif / iw3](https://github.com/nagadomi/nunif)，作者 nagadomi，MIT 许可。所有 2D→3D 的转换工作都由它完成。
- [Depth Anything V2](https://github.com/DepthAnything/Depth-Anything-V2)、[Distill-Any-Depth](https://github.com/Westlake-AGI-Lab/Distill-Any-Depth)、[Video Depth Anything](https://github.com/DepthAnything/Video-Depth-Anything)：深度估计模型。
- [Virtual Desktop](https://www.vrdesktop.net/)：把电脑画面投到 VR 头显。

## 许可证

本仓库中的脚本使用 [MIT](LICENSE) 许可。nunif 和各个模型分别遵循它们自己的许可证。
