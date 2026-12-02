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

## 不再逐个手工补环境

| 以前中断的位置 | 构建入口现在如何处理 | 对下次构建的影响 |
|---|---|---|
| `atldef.h` 缺失 | xwin 固定版本安装时包含 ATL；检查实际头文件和库，不只检查“安装完成”标记 | 新实例也会安装依赖，不靠旧实例里手工复制的文件 |
| `DXGIType.h` 等大小写不一致 | 编译器的 Windows 大小写映射同时覆盖源码、CRT、ATL 和 SDK | 不再每遇到一个文件名就补一个软链接 |
| `location.cc` 路径断言失败 | `linux-path.patch` 随入口自动应用；重复执行不重复改文件 | 保留路径检查，只兼容 `/` 和 `\` 两种分隔符 |
| 资源文件里的中文被报为非法字符 | 保留源码原件，由 Ninja 把固定版本的 GB18030 资源转为 UTF-8，再按 65001 编译 | DLL 的中文版本说明不会被删掉或替换成乱码 |
| 增加映射后大量文件重编 | 映射只管理路径，实际头文件仍由编译器跟踪 | 备份文件不进入映射，映射目录变化不会把已成功的所有目标判为过期 |
| 一个错误就停，下一次才发现另一个 | Ninja 使用 `-k 0` 跑完所有还能独立编译的目标；失败摘要在 `errors.log`，退出结果在 `result.json` | 一轮收齐独立错误，不能编过的目标仍明确失败，不把缺件打包 |

整包编译前会实际编译和链接一个使用 CRT、ATL、混合大小写 SDK 头文件的 x64 DLL，先发现环境问题。`python3 tests/dsw-win64-test.py` 覆盖源码导入、原始换行、版本不一致拒绝和大小写映射的回归。

### GitHub 不通时传源码

优先从已拿到指定提交的机器传原始 Git `.pack` 文件到 `cache/jisu-win64/miniblink132-191f82c33fc0ff9ddaeedab90e6406a54a8e76c6.pack`。`source.py` 导入后检查完整 Git 树，不能用 Windows 导出时被改过换行的压缩包替代。官方原始 `tar.gz` 仍支持导入，也必须通过相同的 Git 树校验。文件可用已有 SSH/SFTP 通道传输，不传账号、令牌或日常登录资料。

这条路线生成的是实验内核 DLL，不是极速安装包。ZIP 附 `source-changes.patch` 和 `source-build.json`，记录实际源代码差异、补丁摘要及 DLL 哈希。Windows 实机运行和重启测试沿用 `tests/miniblink-storage-test.mjs`；主线 `build.yml` 不改。
