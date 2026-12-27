# wynegi 的个人博客

站点地址：<https://wynegi.github.io/>

这是用 **Hexo 8.1.2 + NexT 8.29.1（Gemini 主题）** 重建的博客源码工程。
2023 年的成品网页只保留了生成的 HTML，没有当年的源文件，所以这个工程是从旧成品里
把文章、页面、站点配置和图片「反向还原」回来的，3 篇文章的标题、日期、分类、标签、
永久链接（`/年/月/日/标题/`）以及「关于」「资源」页面都按原站恢复。

> 第一次用或者忘了怎么操作？打开根目录的 **`博客使用教学.docx`**。里面按「日常四步 → 文章格式 → Markdown → 外观设置 → 常见问题」写好了，照着做就行。

## 目录结构

```
.
├─ .github/workflows/deploy.yml   # 推送到 source 分支后自动构建并发布到 master
├─ _config.yml                    # Hexo 站点配置（标题、永久链接、主题、搜索等）
├─ _config.next.yml               # NexT 主题覆盖配置（菜单、侧栏、头像、页脚等）
├─ package.json / package-lock.json
├─ scaffolds/post.md              # 新建文章的默认格式模板
├─ tools/博客助手.ps1              # 图形化博客助手主程序
├─ tools/博客助手.exe              # 编译好的启动器（快捷方式直接指向它，不弹命令行窗口）
├─ tools/launcher.cs               # 启动器源代码（需要重新编译时用）
├─ tools/blog.ico                 # 博客助手快捷方式图标
├─ 博客助手.cmd                    # 备用启动入口（双击即可）
├─ 博客使用教学.docx                # 面向日常使用的中文图文教学
└─ source/
   ├─ _posts/                     # 文章（Markdown）
   │  ├─ 2023-07-07-写在开头.md
   │  ├─ 2023-07-09-最近玩的几部国G.md
   │  └─ 2023-07-10-程序有问题想找还真难搞啊.md
   ├─ about/index.md              # 关于这个网页
   ├─ resources/index.md          # 资源（原站即为空页）
   ├─ tags/index.md               # 标签页
   ├─ categories/index.md         # 分类页
   └─ images/                     # 头像、favicon、logo 等站点图片
```

> `public/` 是构建产物，`node_modules/` 是依赖，二者都已被 `.gitignore` 忽略，不需要提交。

## 图形化博客助手（推荐日常使用）

电脑上已经准备好桌面小工具「博客助手」，**平时写博客不需要打开终端敲命令**。

1. 双击桌面上的 **博客助手** 快捷方式（在开始菜单里搜「博客助手」也能打开）。
2. **新建文章**：点「＋ 新建文章」，输入标题，创建后按提示点「是」，会用 **Obsidian** 打开（Obsidian 会自动保存），写完保存。文件名会自动加上当天日期，例如标题 `AI神力` 会生成 `2026-12-27-AI神力.md`；文章里的标题保持原样。
3. **修改文章**：在文章列表里双击文章名，会用 **Obsidian** 打开；改完保存即可。第一次使用前，请在 Obsidian 里「打开本地仓库」→ 选择 `source/_posts`（只需一次）。
4. **发布**：回到博客助手，点「发布到网站」，核对将要发布的改动并点「发布」。
   弹窗提示发布成功后，GitHub Actions 通常会在 20 秒到 1 分钟内自动重建网站。
5. **先看效果（可选）**：点「本地预览」，等几秒浏览器会自动打开 `http://localhost:4000/`。
   预览只在电脑本机可见，不会上传；改完保存后刷新浏览器即可看到变化，点「停止预览」结束（关闭助手也会自动停止）。

> 写正文时每一段都要从行首**顶格**写，段与段之间**空一行**；不要在行首按 Tab 或留 4 个空格，否则 Markdown 会把整段当成代码块。主题已开启正文段落自动首行缩进（`source/_data/styles.styl`），不需要在段首手动敲空格。

状态栏说明：绿色「已同步」表示本地和 GitHub 一致；橙色表示还有未提交的改动或待推送的提交，
点「发布到网站」即可。「查看部署进度」会打开 GitHub Actions 页面。

新建文章的默认格式由 `scaffolds/post.md` 控制（Hexo 生成时可能微调字段顺序）：

```yaml
title: 文章标题        # 网页显示的标题
categories:            # 默认归入「随便写写」；不需要可删掉这组
  - 随便写写
date: 2026-01-01 12:00:00      # 创建时自动写入当前时间
updated: 2026-01-01 12:00:00   # 初始与 date 相同；大改后可手动改新日期
tags:                  # 标签，留空表示没有；每行一个「  - 标签名」
```

新文章不需要写 `layout` 或 `permalink`：`layout` 默认就是文章，新文章网址按
`/年/月/日/文件名/` 自动生成（文件名含日期前缀，所以新链接形如 `/2026/12/27/2026-12-27-AI神力/`）。
三篇旧文章的文件名已按各自发布时间改成「日期-标题」，但它们各自保留 `permalink`，用来锁定 2023 年的原网址，
原链接 `/2023/07/07/写在开头/`、`/2023/07/09/最近玩的几部国G/`、`/2023/07/10/程序有问题想找还真难搞啊/` 保持不变。
各字段怎么改、能删哪些，详见 `博客使用教学.docx` 第 3 章。

工具文件在 `tools/博客助手.ps1`（主程序）和 `tools/博客助手.exe`（启动器）；桌面和开始菜单的
快捷方式都指向这个 exe，双击后不会出现命令行窗口。快捷方式如果丢了，双击仓库根目录的
`博客助手.cmd` 也能打开；它只列出 `source/_posts/` 里的 Markdown 文章。

## 本地预览（改完想先看看效果）

最简单的方式是在博客助手里点 **「本地预览」**：助手会在后台启动 Hexo 本地服务，
等几秒后自动打开浏览器（默认 <http://localhost:4000/>；端口被占用时会自动换到 4001～4010）。
在 Obsidian 里保存后刷新浏览器即可看到变化；点 **「停止预览」** 或关闭博客助手就会停止服务，
不会上传或影响线上网站。

也可以在命令行里手动预览，需要 Node.js 20.19 及以上（推荐 22 LTS）。在 `D:\资料\wynegi-blog` 里打开终端
（CMD 里先执行 `cd /d D:\资料\wynegi-blog`，PowerShell 里先执行 `cd D:\资料\wynegi-blog`）：

```powershell
npm install        # 第一次或 package.json 变化后执行
npx hexo server    # 启动本地预览
```

浏览器打开 <http://localhost:4000> 即可看到网站；按 `Ctrl + C` 停止。
只生成静态文件（不启动服务）用 `npm run build`，产物在 `public/` 目录。

## 日常更新流程（命令行版，供参考）

1. **新建文章**

   ```powershell
   npx hexo new post "文章标题"
   ```

   会在 `source/_posts/` 下生成 `文章标题.md`（标题里的空格会变成连字符），用任意文本编辑器
   （记事本或 Obsidian 均可）打开，两条 `---` 之间是头部信息（标题、日期、分类、标签），下面的正文用 Markdown 写。
   新建文章会自动带上当前时间作为发布日期，并套用 `scaffolds/post.md` 的默认字段。
   命令行直接执行时文件名不会自动加日期；想和助手一样带日期前缀，用：

   ```powershell
   npx hexo new post "文章标题" --path "$(Get-Date -Format yyyy-MM-dd)-文章标题.md"
   ```

2. **改已有文章或页面**

   直接编辑 `source/_posts/` 下对应的 `.md` 文件，或 `source/about/index.md` 等页面文件。

3. **本地预览确认**：`npx hexo server`，没问题后 `Ctrl + C` 停掉。

4. **提交并推送**

   ```powershell
   git add -A
   git commit -m "写点什么"
   git push
   ```

   推到 GitHub 后，仓库里的 **Actions** 会自动运行 `Deploy Hexo Blog`，
   安装依赖 → `hexo generate` → 把构建结果推送到 `master` 分支，
   一两分钟后刷新 <https://wynegi.github.io/> 就能看到更新。

## 首次推送到 GitHub（已经完成，留作重装参考）

本工程已经连接远程仓库 `origin` 并完成首次推送（分支 `source`）。
如果以后换电脑重新部署，在 `D:\资料\wynegi-blog` 里执行：

```powershell
git remote add origin https://github.com/wynegi/wynegi.github.io.git
git push -u origin source
```

如果用的是 CMD，进入目录要用 `cd /d D:\资料\wynegi-blog`；其余命令和 PowerShell 通用。
推送时会弹出 GitHub 登录/授权窗口，按提示登录 `wynegi` 账号即可。之后发布就只需要
`git push`。如果提示远程已有 `source` 分支不存在之类的问题，请先确认下面的 GitHub 设置：

- 仓库 **Settings → Pages**：Source 选择 `Deploy from a branch`，分支 `master`，目录 `/ (root)`。
  这个仓库原来就是这样配置的，不需要改。
- 仓库 **Settings → Actions → General → Workflow permissions**：勾选/选择
  `Read and write permissions`（工作流需要权限把产物推到 `master`）。若保持只读，
  可以在工作流运行失败页面的提示里按指引改成可写。

## 常见问题

- **为什么发布分支是 `master` 而不是 `gh-pages`？**
  这是 `wynegi.github.io` 这种「用户名.github.io」仓库的 GitHub Pages 机制：
  Pages 直接发布 `master` 分支根目录的内容。所以 `source` 分支放源码，
  `master` 分支放构建产物，互不干扰。以后不要直接改 `master` 里的文件，它们会被覆盖。
- **旧网站文件还在吗？**
  在 `D:\资料\wynegi.github.io-master` 原封未动；本工程只是照着它还原的新源码，
  旧文件可以作为对照或备份保留。
- **旧文章里的一行一行换行会丢吗？**
  `_config.yml` 里已开启 `markdown.breaks: true`，单换行会保留成换行，和旧站排版一致。
- **搜索还能用吗？**
  可以。已启用 `hexo-generator-searchdb` 和 NexT 的本地搜索，搜索数据为 `search.xml`。
- **文章 URL 会变吗？**
  不会。永久链接规则保持 `:year/:month/:day/:title/`，三篇旧文章的链接与原站完全一致。
- **想换主题风格/菜单/头像/页脚年份？**
  站点标题、副标题、简介、作者改 `_config.yml`；菜单、头像、暗色模式、页脚开始年份等改
  `_config.next.yml`。对应的具体位置和改法见 `博客使用教学.docx` 第 5 章。
- **新建文章的默认分类能改吗？**
  能。改 `scaffolds/post.md` 里 `categories` 下的那一行；想默认不分类就删掉 `categories:` 和
  它下一行。改完只影响之后新建的文章，旧文章不受影响。
