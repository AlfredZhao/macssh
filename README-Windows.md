# macssh for Windows

`macssh.ps1` 是独立的 Windows PowerShell 5.1 实现。它直接调用 Windows 的
`ssh.exe` 和 `scp.exe`，不会替换或修改 macOS/Linux 使用的 `macssh` 和
`install.sh`。

## 系统要求

- Windows PowerShell 5.1
- Win32-OpenSSH Client
- `ssh.exe` 和 `scp.exe` 已加入 `PATH`

Windows 10 Enterprise 2016 LTSB 没有系统内置的新版 OpenSSH 可选功能，需由管理员
预先部署 Win32-OpenSSH。安装 macssh 前先检查：

```powershell
Get-Command ssh.exe
Get-Command scp.exe
ssh.exe -V
```

## 安装

在项目目录打开 PowerShell：

```powershell
Set-ExecutionPolicy -Scope Process Bypass
.\install.ps1
macssh --version
```

默认安装到：

```text
%LOCALAPPDATA%\Programs\macssh
```

也可以指定目录：

```powershell
.\install.ps1 -Prefix "$HOME\bin\macssh"
```

## 使用

命令与 macOS/Linux 版本保持一致：

```powershell
macssh add prod --host 10.0.0.8 --user ubuntu --port 22 `
  --key "$HOME\.ssh\prod.pem" --tags production --yes

macssh list
macssh connect prod
macssh test prod
macssh put prod .\app.conf /tmp/app.conf
macssh get prod /var/log/app.log .\app.log
```

配置保存在：

```text
%USERPROFILE%\.ssh\config.d\macssh.conf
```

程序会在 `%USERPROFILE%\.ssh\config` 中加入：

```sshconfig
Include ~/.ssh/config.d/*.conf
```

因此也可以直接执行：

```powershell
ssh.exe prod
scp.exe .\app.conf prod:/tmp/
```

## 后台端口映射

Windows OpenSSH 不使用当前 Bash 版本的 Unix control socket。PowerShell 版本通过
独立的 `ssh.exe` 进程和 PID 状态文件管理隧道：

```powershell
macssh tunnel prod 5902
macssh tunnel prod 5902 --local 15902
macssh tunnel prod 5902 --local 15902 --bind 0.0.0.0
macssh tunnel list
macssh tunnel stop prod 15902
macssh tunnel stop --all
```

后台隧道启用了 `BatchMode=yes`，因此应使用私钥或 Windows `ssh-agent`；它不会在
后台弹出密码或私钥口令提示。

## 与 macOS/Linux 版本的差异

- Windows 版本不写入 macOS 专用的 `UseKeychain`。
- Windows 隧道使用进程 PID，而不是 `ControlMaster` Unix socket。
- 原生 Windows 暂不支持 `macssh connect --log`。普通连接不受影响。
- Windows 私钥路径与 macOS/Linux 路径不同，需要分别配置。

## 开发测试

在 Windows PowerShell 5.1 中执行：

```powershell
.\test-windows.ps1
```

macOS/Linux 的原有回归测试仍然是：

```bash
./test.sh
```
