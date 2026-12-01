# 魔搭构建 MiniBlink Windows x64 内核

在魔搭的 Linux 终端中用同一个入口启动、续编和查进度：

```bash
source /mnt/workspace/dsw-build/build-env.sh
bash /mnt/workspace/dsw-build/src/jisu-win64/jisu-browser/tools/dsw-win64/run.sh start
bash /mnt/workspace/dsw-build/src/jisu-win64/jisu-browser/tools/dsw-win64/run.sh status
```

`start` 不占用终端。实例停机后，重新开机再跑同一个命令；不删除缓存。`status` 显示当前步骤和日志尾部，进入编译后显示已完成的任务数。日志在 `out/jisu-win64/`。ZIP 与 `source-build.json` 在同目录下的内核提交子目录。

`recipe.json`、`compile.tsv`、`archive.tsv` 固定了成功的 [Windows 基线构建](https://github.com/lop-spec/jisu-browser/actions/runs/46390998676)所用的源文件、编译参数和链接顺序。升级 MiniBlink 源码时一起更新。通过哈希核对下载，工具链装进 `toolchains/jisu-win64/`，Ninja 中间产物留在 `cache/jisu-win64/`；不用每次下载和全量编译。

这条路线生成的是实验内核 DLL，不是极速安装包。Windows 实机运行和重启测试沿用 `tests/miniblink-storage-test.mjs`；主线 `build.yml` 不改。若 GitHub 连接中断，可从有权限的机器传入原始源码压缩包，编译入口会核对 Git 树；不传账号、令牌或日常登录资料。
