#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""通用 GitHub Release 发布器（零依赖，仅 Python 标准库）。

「创建 Release + 附带说明（Markdown）+ 上传资产」三步原子化完成，幂等可重跑。
token 优先级：环境变量 GH_TOKEN > 本地 .env（gitignored，绝不入库）> git 凭据库兜底。
不打印、不落盘任何凭据。

用法一（参数模式，与 18_comparePakage 参考脚本兼容）：
    python publish-release.py <资产路径> <说明md路径> [资产显示名]

用法二（配置模式，参数零硬编码）：
    python publish-release.py --config <config.json> --asset <资产路径> [--version <VER>] [--display-name <名字>]

配置模式从 config.json 的 github_release 块读取：
    repo                 仓库坐标 owner/name（缺省回退 git remote 推断）
    asset.name_pattern   从资产文件名提取前缀与版本号的正则（named group: prefix/ver，可省略 ver）
    asset.publish_copy_pattern  发布显示名模板（占位符 <PREFIX> <VER> <NAME> <BASE> <EXT>）
    notes.dir / notes.template  / notes.auto_fallback / notes.title
                             说明文件定位；缺失时用 notes.git_log_template 生成自动说明
    tag.from             asset_name | env | version_file | git_describe | date（按序回退）

环境变量（均可选，优先级高于配置推断）：
    GH_REPO / GH_TAG / GH_TOKEN / GH_TARGET / GH_DRAFT / GH_PRERELEASE
    GH_API_BASE / GH_DRY_RUN(1=只打印不发布) / GH_NOTES(显式说明文件路径)
"""
import argparse
import datetime
import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request


def _read_text(path):
    """读取文本文件，编码回退：utf-8 -> gbk -> 系统默认。

    兼容中文 Windows 下记事本以 GBK 保存的 .md 说明文件。
    """
    import locale
    for enc in ("utf-8", "gbk", None):
        try:
            with open(path, encoding=enc) as f:
                return f.read()
        except (UnicodeDecodeError, UnicodeError):
            continue
    with open(path, encoding=locale.getpreferredencoding(False)) as f:
        return f.read()


def _load_dotenv():
    """从本地 .env 读取配置（GH_TOKEN 等），不覆盖已存在的环境变量。

    查找顺序：当前工作目录 -> 脚本所在目录 -> 脚本上级目录。
    .env 已被 .gitignore 忽略，不会入库；入库模板用 .env.example。
    """
    here = os.path.dirname(os.path.abspath(__file__))
    candidates = []
    for d in (os.getcwd(), here, os.path.dirname(here)):
        p = os.path.join(d, ".env")
        if p not in candidates:
            candidates.append(p)
    for p in candidates:
        if not os.path.isfile(p):
            continue
        try:
            with open(p, encoding="utf-8") as f:
                for raw in f:
                    line = raw.strip()
                    if not line or line.startswith("#") or "=" not in line:
                        continue
                    k, v = line.split("=", 1)
                    k, v = k.strip(), v.strip()
                    if len(v) >= 2 and v[0] in ("'", '"') and v[-1] == v[0]:
                        v = v[1:-1]
                    if k and k not in os.environ:
                        os.environ[k] = v
        except Exception:
            pass


def sh(cmd):
    """跑一条 shell 命令，返回 stdout（失败返回空串，不抛）。"""
    try:
        out = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=30)
        return (out.stdout or "").strip()
    except Exception:
        return ""


def detect_repo():
    url = sh("git remote get-url origin")
    url = url.replace("git@github.com:", "https://github.com/").replace(".git", "")
    if "github.com/" in url:
        return url.split("github.com/", 1)[1].strip("/")
    return ""


def detect_latest_tag():
    return sh("git describe --tags --abbrev=0")


def detect_branch():
    return sh("git rev-parse --abbrev-ref HEAD") or "master"


def fetch_token():
    """复用 git 凭据库里的 github.com 密码（即 PAT/凭证）。

    必须用 Python 子进程直接喂 stdin，不能依赖 shell 的 `printf | git
    credential fill`（Windows 原生 CMD 没有 printf，.bat 环境下会失败）。
    """
    try:
        proc = subprocess.run(
            ["git", "credential", "fill"],
            input="protocol=https\nhost=github.com\n\n",
            capture_output=True, text=True, timeout=30,
        )
        for line in (proc.stdout or "").splitlines():
            if line.startswith("password="):
                return line[len("password="):].strip()
    except Exception:
        pass
    return ""


class Publisher:
    def __init__(self):
        self.api_base = os.environ.get("GH_API_BASE", "https://api.github.com").rstrip("/")
        self.repo = (os.environ.get("GH_REPO") or "").strip()
        self.tag = (os.environ.get("GH_TAG") or "").strip()
        self.token = (os.environ.get("GH_TOKEN") or "").strip()
        self.target = (os.environ.get("GH_TARGET") or "").strip()
        self.draft = os.environ.get("GH_DRAFT", "0") == "1"
        self.prerelease = os.environ.get("GH_PRERELEASE", "0") == "1"
        self.dry_run = os.environ.get("GH_DRY_RUN", "0") == "1"

    def api(self, path, data=None, method=None, base=None):
        base = base or self.api_base
        body = json.dumps(data).encode("utf-8") if data is not None else None
        last = None
        for _attempt in range(5):
            try:
                req = urllib.request.Request(
                    base + path, data=body,
                    method=method or ("POST" if body else "GET"),
                    headers={
                        "Authorization": "Bearer " + self.token,
                        "Accept": "application/vnd.github+json",
                        "User-Agent": "publish-release",
                        "Content-Type": "application/json",
                    })
                with urllib.request.urlopen(req, timeout=90) as r:
                    txt = r.read().decode("utf-8")
                    return r.status, (json.loads(txt) if txt else None)
            except urllib.error.HTTPError as e:
                payload = e.read().decode("utf-8", "replace")
                try:
                    parsed = json.loads(payload) if payload else None
                except Exception:
                    parsed = None
                last = (e.code, parsed or payload)
                if e.code in (409, 422):
                    return e.code, parsed
                if e.code in (403, 429, 500, 502, 503):
                    time.sleep(10)
                    continue
                return last
            except Exception as e:
                last = ("EXC", str(e))
                time.sleep(10)
        return last

    def get_existing_release_by_tag(self, tag):
        st, resp = self.api(f"/repos/{self.repo}/releases/tags/{tag}")
        if st == 200 and isinstance(resp, dict):
            return resp
        return None

    def release_asset(self, release, asset_path, display_name):
        for a in release.get("assets", []) or []:
            if a.get("name") == display_name:
                print(f"  资产 {display_name} 已存在，跳过上传")
                return True
        upload_url = release.get("upload_url", "").split("{", 1)[0]
        if not upload_url:
            print("  Release 缺少 upload_url，无法上传")
            return False
        data = open(asset_path, "rb").read()
        st, resp = self.api(
            upload_url + "?" + urllib.parse.urlencode({"name": display_name}),
            data=data, method="POST", base=_extract_origin(upload_url))
        ok = st in (200, 201)
        print(("  上传成功: " if ok else "  上传失败: ") + display_name)
        if not ok:
            print("  " + json.dumps(resp, ensure_ascii=False)[:400])
        return ok

    def publish(self, asset, notes, display_name):
        asset = os.path.abspath(asset)
        notes = os.path.abspath(notes)
        if not self.repo:
            self.repo = detect_repo()
        if not self.target:
            self.target = detect_branch()
        if not os.path.isfile(asset):
            sys.exit(f"资产不存在: {asset}")
        if not os.path.isfile(notes):
            sys.exit(f"说明文件不存在: {notes}")
        if not self.tag:
            sys.exit("无法确定标签（GH_TAG 未设且无法从资产名/版本文件/git tag 推导）")

        print(f"仓库={self.repo}  标签={self.tag}  目标={self.target}  "
              f"draft={self.draft} prerelease={self.prerelease}")
        print(f"资产={asset}\n显示名={display_name}\n说明={notes}")

        body = _read_text(notes)

        if self.dry_run:
            size = os.path.getsize(asset)
            print("\n[DRY-RUN] 以下动作【不会】真正执行：")
            print(f"  POST /repos/{self.repo}/releases")
            print(f"    tag_name   = {self.tag}")
            print(f"    target     = {self.target}")
            print(f"    name       = {display_name}")
            print(f"    draft      = {self.draft}  prerelease = {self.prerelease}")
            print(f"    body 长度  = {len(body)} 字符")
            print(f"  UPLOAD 资产  = {display_name}  ({size} bytes)")
            print("  （清除 GH_DRY_RUN 后重跑即可真正发布）")
            return

        if not self.token:
            self.token = fetch_token()
        if len(self.token or "") < 20:
            sys.exit("GH_TOKEN 缺失（环境变量、.env、git 凭据库均未取到 github.com 凭证）")

        st, resp = self.api(f"/repos/{self.repo}/releases", {
            "tag_name": self.tag,
            "target_commitish": self.target,
            "name": display_name,
            "body": body,
            "draft": self.draft,
            "prerelease": self.prerelease,
        })
        if st not in (200, 201, 409, 422):
            print("create release 失败:", st, json.dumps(resp, ensure_ascii=False)[:800])
            sys.exit(1)

        if isinstance(resp, dict) and "upload_url" in resp:
            release = resp
        else:
            release = self.get_existing_release_by_tag(self.tag)
            if not release:
                print("无法获取已有 Release:", json.dumps(resp, ensure_ascii=False)[:400])
                sys.exit(1)
        print("release id:", release.get("id"), "html:", release.get("html_url"))

        if not self.release_asset(release, asset, display_name):
            sys.exit(1)
        print("\n[完成] " + (release.get("html_url") or ""))


def _extract_origin(url):
    m = re.match(r"https?://[^/]+", url)
    return m.group(0) if m else "https://api.github.com"


def load_cfg(path):
    with open(path, encoding="utf-8") as f:
        cfg = json.load(f)
    gh = cfg.get("github_release")
    if not gh:
        sys.exit(f"config 缺少 github_release 块: {path}")
    return cfg, gh


def _tag_sources(gh):
    srcs = (gh.get("tag") or {}).get("from") or "asset_name"
    return [s.strip() for s in re.split(r"[|,]", srcs)]


def _resolve_version_source(source, gh, asset_name):
    tag_cfg = gh.get("tag") or {}
    if source == "env":
        return (os.environ.get("GH_TAG") or "").strip()
    if source == "version_file":
        rex = tag_cfg.get("version_regex", r"(\d+(?:\.\d+)+)")
        for cand in tag_cfg.get("version_file_candidates", []):
            if os.path.isfile(cand):
                m = re.search(rex, _read_text(cand))
                if m:
                    return m.group(1)
        return ""
    if source == "git_describe":
        return detect_latest_tag()
    if source == "date":
        return datetime.date.today().strftime("%Y%m%d")
    if source == "asset_name":
        m = re.search(r"(\d+(?:\.\d+)+)", asset_name)
        return m.group(1) if m else ""
    return ""


def _js_to_py_pattern(pat):
    """配置沿用 JS 命名组 (?<name>，转换为 Python (?P<name>。"""
    return re.sub(r"\(\?<([A-Za-z_][A-Za-z0-9_]*)>", r"(?P<\1>", pat)


def resolve_from_config(gh, asset, version, display_name):
    """按配置推导 (tag, notes, display_name)。"""
    name = os.path.basename(asset)
    base = os.path.splitext(name)[0]
    acfg = gh.get("asset") or {}
    prefix = base
    ver = version or ""
    npat = acfg.get("name_pattern")
    if npat:
        m = re.match(_js_to_py_pattern(npat), name)
        if m:
            gd = m.groupdict()
            prefix = gd.get("prefix") or prefix
            if not ver:
                ver = gd.get("ver") or ""
    if not ver:
        for s in _tag_sources(gh):
            ver = _resolve_version_source(s, gh, name)
            if ver:
                break
    if not ver:
        fb = (gh.get("tag") or {}).get("fallback")
        if fb:
            ver = _resolve_version_source(fb, gh, name)

    # 说明文件
    notes = (os.environ.get("GH_NOTES") or "").strip()
    ncfg = gh.get("notes") or {}
    if not notes:
        tdir = ncfg.get("dir", ".")
        for pat_key in ("template", "auto_fallback"):
            pat = ncfg.get(pat_key)
            if not pat or not ver:
                continue
            fname = pat.replace("<VER>", ver)
            p = os.path.join(tdir, fname)
            if os.path.isfile(p):
                notes = p
                break
    if not notes and ver:
        # 自动说明：git log 生成
        fname = (ncfg.get("auto_fallback") or "release-notes-<VER>.auto.md").replace("<VER>", ver)
        notes = os.path.join(ncfg.get("dir", "."), fname)
        os.makedirs(os.path.dirname(notes) or ".", exist_ok=True)
        title = (ncfg.get("title") or "Release <VER>").replace("<VER>", ver)
        log = sh("git log --no-merges --oneline -20 2>nul")
        with open(notes, "w", encoding="utf-8") as f:
            f.write(f"# {title}\n\n"
                    "自动生成的发布说明（基于 git 提交记录），正式发布前请替换为正式说明。\n\n"
                    + (log or "(无提交记录)") + "\n")
        print(f"  [提示] 未找到正式说明，已用 git log 生成: {notes}")

    dcfg = gh.get("asset", {}).get("publish_copy_pattern")
    if not display_name:
        if dcfg and ver:
            display_name = (dcfg.replace("<PREFIX>", str(prefix))
                            .replace("<VER>", ver)
                            .replace("<NAME>", os.path.splitext(name)[0])
                            .replace("<BASE>", os.path.splitext(name)[0])
                            .replace("<EXT>", os.path.splitext(name)[1].lstrip(".")))
        else:
            display_name = name
    return ver, notes, display_name


def main():
    ap = argparse.ArgumentParser(description="通用 GitHub Release 发布器（零依赖）")
    ap.add_argument("args", nargs="*", help="参数模式: <资产> <说明md> [显示名]")
    ap.add_argument("--config", help="配置模式: config.json 路径")
    ap.add_argument("--asset", help="配置模式: 资产路径")
    ap.add_argument("--version", help="配置模式: 显式版本号")
    ap.add_argument("--display-name", dest="display_name", help="配置模式: 资产显示名")
    ap.add_argument("--notes", help="配置模式: 显式说明文件路径")
    ns = ap.parse_args()

    _load_dotenv()
    pub = Publisher()

    if ns.config:
        asset = ns.asset or (ns.args[0] if ns.args else "")
        if not asset:
            sys.exit("配置模式需要 --asset <路径>")
        cfg, gh = load_cfg(ns.config)
        if not pub.repo:
            pub.repo = (gh.get("repo") or "").strip()
        if ns.notes:
            os.environ["GH_NOTES"] = ns.notes
        ver, notes, display = resolve_from_config(gh, os.path.abspath(asset),
                                                  ns.version, ns.display_name)
        if ver and not pub.tag:
            pub.tag = ver
        if not (notes and display):
            sys.exit(f"无法从配置推导说明文件/显示名（ver={ver} notes={notes or '<未找到>'}）")
        pub.publish(asset, notes, display)
    else:
        if len(ns.args) < 2:
            sys.exit("用法: publish-release.py [--config cfg.json --asset 路径] | "
                     "<资产路径> <说明md路径> [资产显示名]")
        display = ns.args[2] if len(ns.args) > 2 else os.path.basename(ns.args[0])
        pub.publish(ns.args[0], ns.args[1], display)


if __name__ == "__main__":
    main()
