# macssh 使用手册

`macssh` 是一个面向 macOS Terminal 的轻量 SSH 主机管理工具。它使用 macOS 自带的 OpenSSH，不保存密码和私钥内容。

Linux 继续使用当前 Bash 版本。Windows 提供独立的 PowerShell 5.1 实现
`macssh.ps1`，不会改变 macOS/Linux 的安装和运行方式；安装方法见
`README-Windows.md`。

## 1. 安装

在项目目录执行：

```bash
chmod +x macssh install.sh
./install.sh
```

默认安装到 `/usr/local/bin/macssh`。如果没有写入权限，可以安装到当前用户目录：

```bash
mkdir -p "$HOME/.local/bin"
PREFIX="$HOME/.local" ./install.sh
```

验证安装：

```bash
macssh --version
```

## 2. 添加主机

交互式添加：

```bash
macssh add
```

按照提示输入主机名称、地址、用户、端口和私钥路径。私钥路径可以留空。

也可以通过一条命令添加：

```bash
macssh add prod \
  --host 10.0.0.8 \
  --user ubuntu \
  --port 22 \
  --key ~/.ssh/prod.pem \
  --tags production
```

通过跳板机连接：

```bash
macssh add internal-db \
  --host 10.0.2.15 \
  --user oracle \
  --key ~/.ssh/db.pem \
  --jump bastion
```

其中 `bastion` 应当是已经配置好的主机名称。

## 3. 查看和连接

```bash
macssh list            # 查看所有主机
macssh connect prod         # 连接指定主机
macssh connect prod --log   # 连接并保存可读会话日志到 ~/ssh-logs
macssh                 # 从编号菜单选择主机
macssh test prod       # 测试 Key 登录
```

`--log` 会保存一份可读的会话日志到 `~/ssh-logs/<主机名>-<时间>.log`。不加该参数时，连接行为与原来相同。

日志会去掉颜色和响铃，并把进度条、spinner，以及 Codex 这类全屏 TUI 的清屏/光标重绘折叠成终端最终看到的内容。

## 4. 修改和删除

```bash
macssh edit prod       # 修改，直接回车保留原值
macssh remove prod     # 删除，执行前要求确认
```

## 5. 后台端口映射

将本机端口映射到远程主机的 `127.0.0.1`：

```bash
# 本机 5902 -> prod 主机的 127.0.0.1:5902
macssh tunnel prod 5902

# 本机 15902 -> prod 主机的 127.0.0.1:5902
macssh tunnel prod 5902 --local 15902

# 显式监听所有本机 IPv4 网卡，允许局域网设备通过本机 IP 访问
macssh tunnel prod 5902 --bind 0.0.0.0

# 只监听指定的局域网网卡地址
macssh tunnel prod 5902 --local 15902 --bind 192.168.1.10
```

隧道连接成功后自动在后台运行，不占用当前终端。需要 SSH 压缩时可以增加 `--compress`。

查看和停止由 macssh 启动的隧道：

```bash
macssh tunnel list
macssh tunnel stop prod 15902
macssh tunnel stop --all
```

`port` 是 `tunnel` 的简写，例如 `macssh port prod 5902`。默认只监听本机
`127.0.0.1`，不会直接暴露到局域网。只有显式指定 `--bind` 才会监听其他
IPv4 地址；使用 `--bind 0.0.0.0` 会向所有本机 IPv4 网卡开放端口，请同时检查
macOS 防火墙并确保局域网可信。状态文件保存在
`~/.ssh/macssh-tunnels/`。`kill` 也可以作为 `stop` 的别名。

## 6. 上传和下载

在本机再开一个终端标签页即可传输，不必断开当前 SSH。

```bash
macssh put prod ./app.conf /etc/app/
macssh put prod ./dist /opt/app
macssh get prod /var/log/app.log ./
macssh get prod /opt/app/dist ./dist
```

省略远端路径时，文件传到远端家目录；省略本地路径时，下载到当前目录。文件夹会递归复制，跳板机同样生效。

`macssh` 生成的是标准 OpenSSH 配置，因此上传和下载也可以直接使用原生
`scp`。需要通配符或一次传输多个文件时，使用 `scp` 更灵活：

```bash
# 上传多个文件
scp ./dist/*.zip prod:/tmp/

# 下载多个文件；请用单引号避免通配符被本地 Shell 提前处理
scp 'prod:/var/log/*.zip' ./downloads/

# 上传或下载整个目录
scp -r ./dist prod:/opt/app/
scp -r prod:/opt/app/dist ./
```

`macssh get` 支持远端通配符，例如：

```bash
macssh get prod '/var/log/xx*.zip' ./downloads/
```

`macssh put` 目前仅支持单个本地文件或目录，不支持本地通配符或一次上传
多个文件。`put` / `get` 是更易记的传输封装，并会自动处理目录递归；
`upload` / `download` 是它们的别名。大目录增量同步仍可直接使用 `rsync`。

## 7. 使用原生 SSH 工具

`macssh` 生成标准 OpenSSH 配置，因此也可以直接使用：

```bash
ssh prod
scp local.txt prod:/tmp/
sftp prod
```

## 8. 配置文件

主机配置保存在：

```text
~/.ssh/config.d/macssh.conf
```

首次运行时，程序会在 `~/.ssh/config` 中加入：

```sshconfig
Include ~/.ssh/config.d/*.conf
```

```bash
macssh path            # 查看配置文件路径
macssh config          # 编辑原始 SSH 配置
```

## 9. 命令速查

```text
macssh                  选择并连接主机
macssh add [名称]       添加主机
macssh list             查看主机
macssh connect [名称] [--log]  连接主机，可选记录会话日志
macssh tunnel <名称> <远程端口> [--local 本地端口] [--bind IPv4地址]  启动后台端口映射
macssh tunnel list              查看活动端口映射
macssh tunnel stop <名称> <本地端口>  停止端口映射
macssh tunnel stop --all        停止全部端口映射
macssh test <名称>      测试 Key 登录
macssh put <名称> <本地> [远端]   上传文件或文件夹
macssh get <名称> <远端> [本地]   下载文件或文件夹
macssh edit <名称>      修改主机
macssh remove <名称>    删除主机
macssh config           编辑原始 SSH 配置
macssh path             显示配置文件路径
macssh help             显示命令帮助
```

程序不会保存密码，也不会复制或修改私钥。带口令的私钥仍由 macOS Keychain 和 `ssh-agent` 管理。
