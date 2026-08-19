# USM SOCKS Gateway Docker

把当前可工作的链路封装成一个 Docker 容器：

```text
客户端 -> Docker Host :8000
          -> socat
          -> OpenSSH ControlMaster session channel
          -> USM 10.246.250.218:60022
          -> usm-ProxyCommand-nc
          -> root@172.29.25.2
          -> nc 127.0.0.1:8999
          -> 172.29.25.2 上已有 SOCKS5
          -> 目标内网
```

重点：容器不使用 `ssh -L/-D` 穿过 USM，因此不依赖被 USM 禁止的 `direct-tcpip`。每个客户端 TCP 连接使用一个普通 SSH `session/exec` channel，并复用同一条由 `autossh` 维护的 SSH ControlMaster 连接。

## 前提

172.29.25.2 上已经有 SOCKS5 服务监听：

```bash
ss -lntp | grep 8999
```

期望至少有：

```text
127.0.0.1:8999
```

并且现有 USM 命令能够访问 172.29.25.2：

```bash
ssh \
  -o 'ProxyCommand=ssh -i /Users/wangzq/data/evayinfo/code/env/ssh/dev -o IdentitiesOnly=yes -p 60022 -q sunrs@10.246.250.218 usm-ProxyCommand-nc --target %h:%p' \
  root@172.29.25.2
```

## 启动

### 使用 GitHub Container Registry 镜像

`docker-compose.yml` 默认使用 GitHub Actions 发布的多架构镜像：

```text
ghcr.io/w101723/mingyu-usm-socks-gateway:latest
```

该镜像支持 `linux/amd64` 和 `linux/arm64`；Docker 会根据当前主机架构自动拉取适配的镜像。推送到 `main` 分支后，GitHub Actions 会更新 `latest` 与 `main` 标签，并额外生成 `sha-<短提交 SHA>` 标签。

如果 GitHub Package 仍为私有，请先使用具有 `read:packages` 权限的 GitHub token 登录：

```bash
echo "$GHCR_TOKEN" | docker login ghcr.io -u w101723 --password-stdin
```

复制环境变量模板后，直接启动：

```bash
cp .env.example .env
docker compose pull
docker compose up -d
```

### 本地构建

如需修改镜像内容后在本地构建，将 `docker-compose.yml` 中的：

```yaml
image: ghcr.io/w101723/mingyu-usm-socks-gateway:latest
```

替换为：

```yaml
build: .
```

然后按下面的环境变量配置启动。

复制环境变量模板：

```bash
cp .env.example .env
```

当前配置已经预填：

```text
USM      = sunrs@10.246.250.218:60022
Target   = root@172.29.25.2:22
Remote SOCKS = 127.0.0.1:8999
Local SOCKS bridge = 0.0.0.0:8000
```

然后：

```bash
docker compose up -d --build
```

日志：

```bash
docker compose logs -f
```

成功时会看到类似：

```text
SSH master ready: root@172.29.25.2:22 via sunrs@10.246.250.218:60022
SOCKS bridge listening on 0.0.0.0:8000 -> 172.29.25.2 -> 127.0.0.1:8999
```

## 测试

Mac 本机：

```bash
nc -v -X 5 -x 127.0.0.1:8000 172.29.25.3 22
```

成功应看到类似：

```text
Connection to 172.29.25.3 port 22 succeeded!
SSH-2.0-OpenSSH_8.2
```

SSH：

```bash
ssh -o 'ProxyCommand=/usr/bin/nc -X 5 -x 127.0.0.1:8000 %h %p' root@172.29.25.3
```

其他机器使用 Docker Host 的 IP：

```text
socks5://<Mac-IP>:8000
```

## SSH 连接复用

容器内 `autossh` 建立唯一 ControlMaster：

```text
1 x SSH transport
    |-- session 1 -> nc 127.0.0.1:8999
    |-- session 2 -> nc 127.0.0.1:8999
    `-- session N -> nc 127.0.0.1:8999
```

因此并发连接不会重复进行完整的 USM SSH 握手和认证。

## 自动重连

`autossh` 使用：

```text
ServerAliveInterval=30
ServerAliveCountMax=3
```

SSH 主连接异常后 autossh 会重新建立 ControlMaster。已经存在的 TCP 会话会断开，但新的 SOCKS 连接会在 Master 恢复后继续工作。

容器本身配置：

```yaml
restart: unless-stopped
```

如果 `socat` 或 `autossh` 主进程异常退出，Docker 会重新启动整个容器。

## 目标机 root 的认证

跳板机 `sunrs@10.246.250.218` 固定使用 `USM_KEY_FILE`。

`root@172.29.25.2` 默认使用 macOS Docker Desktop 暴露的 ssh-agent：

```text
/run/host-services/ssh-auth.sock -> /ssh-agent
```

因此先确保 Mac 上：

```bash
ssh-add -l
```

能看到可以登录 `root@172.29.25.2` 的密钥。

如果不想使用 ssh-agent，可以挂载第二把目标机私钥。取消 `docker-compose.yml` 中这一行的注释：

```yaml
# - "${TARGET_KEY_FILE}:/keys/target_key:ro"
```

然后 `.env`：

```text
TARGET_KEY_FILE=/absolute/path/to/root-key
TARGET_KEY_SOURCE=/keys/target_key
```

## 安全提醒

当前：

```text
0.0.0.0:8000
```

意味着 Docker Host 所有可达网络接口都会暴露这个 SOCKS5，而且这层没有用户名/密码认证。只在可信网络使用；如果只需要本机，把 compose 的端口映射改成：

```yaml
ports:
  - "127.0.0.1:8000:8000"
```
