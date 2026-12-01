# 魔搭构建 MiniBlink Windows x64 内核

魔搭实例启动后，在 Linux 终端执行一条命令：

```bash
bash /mnt/workspace/dsw-build/build-jisu.sh
```

这会在后台开始或续编，不占用终端。首次部署时，把持久盘上的极速主仓 `origin` 指向 `https://github.com/lop-spec/jisu-browser.git`，并执行一次 `ln -s src/jisu-win64/jisu-browser/tools/dsw-win64/run.sh /mnt/workspace/dsw-build/build-jisu.sh`。后续在工作站把改动推到 `main` 即可，不必再往魔搭手传代码。拉取失败会停在 `sync-main`，不会用旧代码冒充新版。

| 命令参数 | 用途 |
|---|---|
| 不加参数 | 拉取极速主仓 `origin/main` 的增量，然后开始或续编；已经备好的 MiniBlink 源码和工具不重下 |
| `check` | 检查持久盘是否齐全，不联网 |
| `status` | 看当前步骤、编译进度和日志尾部 |
| `prepare` | 只补齐缺少的源码和工具，不编译 |

LLVM、Windows SDK/CRT、xwin、NASM 和 Ninja 都保存在 `toolchains/jisu-win64/`；Bash 和 Python 3 来自魔搭 Ubuntu 镜像。不要清理 `cache/jisu-win64/`，那里保留已下载的软件包和编译结果。日志在 `out/jisu-win64/`，ZIP 和 `source-build.json` 在该目录下的内核提交子目录。

`recipe.json`、`compile.tsv`、`archive.tsv` 固定了成功的 [Windows 基线构建](https://github.com/lop-spec/jisu-browser/actions/runs/46390998676)所用的源文件、编译参数和链接顺序。升级 MiniBlink 源码时一起更新。通过哈希核对下载，工具链装进 `toolchains/jisu-win64/`，Ninja 中间产物留在 `cache/jisu-win64/`；不用每次下载和全量编译。

这条路线生成的是实验内核 DLL，不是极速安装包。Windows 实机运行和重启测试沿用 `tests/miniblink-storage-test.mjs`；主线 `build.yml` 不改。若 GitHub 连接中断，可从有权限的机器传入原始源码压缩包，编译入口会核对 Git 树；不传账号、令牌或日常登录资料。
