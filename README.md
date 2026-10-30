# 赛博女友「小雅」 · CodexQQSkin

<p align="center">
  <img src="social-preview.png" alt="赛博女友小雅 · 社交预览图" width="640">
</p>

**AI 数字人工作台** —— 单文件前端 + 纯标准库 Python 服务。本地优先、数据不出本机；HeyGen / 腾讯智影双数字人引擎经服务端反向代理调用，**API 密钥永不落地前端**。

> 「傲娇人设引擎」驱动情绪状态机与关系进度；字幕、记忆、语音兜底全部本地闭环，**离线 100% 可用**。

---

## ✨ 特性

- 📦 **单文件可执行分发**：`dist/CodexQQSkin.exe`（PyInstaller onefile）双击即用，已内联前端与全部依赖，无需安装 Python
- 🖥 **零构建前端**：`index.html` + `assets/`，基于 Bootstrap 5.3.3 + Bootstrap Icons 1.11.3（已 vendor 到 `assets/vendor/`，离线可用），无 npm 构建步骤
- 🔑 **密钥服务端留存**：`/api/heygen/*`、`/api/zhiying/*` 由 `server.py` 注入密钥与腾讯云 TC3-HMAC-SHA256 签名，前端只传文本与 Avatar/Voice ID
- 🧠 **傲娇人设引擎**：关键词 + 情绪状态机，人设/词库/场景/记忆/主题包全部外置可换
- 🛡 **安全与合规内建**：SSRF 出站白名单校验、CORS、路径穿越防护、并发信号量 503 fail-fast、危机信号本地兜底
- 🌐 **双后端栈**：纯标准库 `server.py` 一键启动（零 pip 依赖），或 `app_asgi.py`（FastAPI/Starlette + uvicorn）接入现代 ASGI 栈——安全引擎完全复用，不分叉
- 📴 **离线硬指标**：记忆、人设、字幕导出、语音兜底本地闭环，断网功能不降级

## 🚀 快速开始

### 方式一 · 免安装可执行（推荐）

直接运行已打包的程序：

```
dist/CodexQQSkin.exe
```

首次启动会自动打开浏览器 `http://127.0.0.1:8080`。

### 方式二 · 标准库源码（零依赖，无需 pip install）

```bash
python server.py          # 自动打开 http://127.0.0.1:8080
```

### 方式三 · ASGI 开发形态（FastAPI/Starlette + uvicorn）

```bash
pip install fastapi starlette uvicorn pydantic anyio h11 click
python run_asgi.py        # 默认监听 127.0.0.1:8080（可用 PORT 环境变量改端口）
```

### 密钥配置优先级

**环境变量 > keys.json（或 `keys.example.json` 改名）**

| 变量 | 说明 |
|---|---|
| `HEYGEN_API_KEY` | HeyGen API Key（或 `keys.json` 的 `"heygen"` 字段） |
| `ZHIYING_SECRET_ID` / `ZHIYING_SECRET_KEY` | 腾讯云数智人（或 `keys.json` 对应字段） |
| `ZHIYING_REGION` | 默认 `ap-guangzhou` |
| `ZHIYING_VERSION` | 默认 `2022-05-31` |
| `LLM_ENDPOINT` / `TTS_ENDPOINT` | 大模型 / TTS 后端地址（亦可在设置面板填写，持久化到服务端 `xiaoya_config.json`） |

## 📦 分发与构建

项目内置一条 PyInstaller 打包链路，把前端静态资源与 Python 服务冻结为单文件可执行：

```
script/build_package.ps1        # 主打包脚本（也可双击 script/构建打包.bat）
script/build_frontend.ps1       # 前端压缩 + 同步到 dist/
```

构建前所需环境（构建机，非运行机）：

- Python ≥ 3.10，且已安装 `pyinstaller`
- 运行时依赖：`fastapi starlette uvicorn pydantic anyio h11 click`
- 执行：`cd script && powershell -ExecutionPolicy Bypass -File build_package.ps1`

产物为 `dist/CodexQQSkin.exe`（onefile）。打包前脚本会按 `config.json` 中
`build_safeguards.stop_before_build.image_name` 配置，**仅按映像名精准结束**上一次运行的旧实例以释放文件锁，绝不做端口无差别强杀。

## 🏗 架构

```
index.html（单文件前端，Bootstrap 5.3.3，零 npm 构建）
    │  仅文本 / Avatar / Voice ID
    ▼
server.py ── 静态托管 + 安全代理引擎（纯标准库，零 pip 依赖）
    ├── /api/heygen/*   → HeyGen（服务端注入 API Key）
    ├── /api/zhiying/*  → 腾讯智影 CreateVideo / DescribeVideo（TC3 签名）
    ├── _safe_target()  → SSRF 出站白名单校验
    └── xiaoya_config.json（服务端配置兜底）
          ▲ 引擎完全复用
app_asgi.py ── FastAPI/Starlette 胶水层（可选，uvicorn 运行）
    └── run_asgi.py ── ASGI 启动器
          ▼
    PyInstaller onefile → dist/CodexQQSkin.exe（单文件分发）
```

## 📚 设计文档

| 文档 | 内容 |
|---|---|
| [概要设计](docs/概要设计.md) | 模块划分 / 数据结构 / 接口契约 |
| [详细设计_M0_合规基建](docs/详细设计_M0_合规基建.md) | 隐私边界 / SSRF / 危机兜底 / LLM 护栏 |
| [优化需求规格说明书](docs/优化需求规格说明书.md) | REQ-COMP/PER/MM/VO/FUN/CT/BIZ 全量需求 |
| [小雅_竞品分析与优化路线图](docs/小雅_竞品分析与优化路线图.html) | 竞品扫描与路线图 |

## ⚠️ 免责声明

- 「小雅」为**虚构 AI 陪伴角色**，输出内容由 AI 生成，不构成任何心理咨询或专业建议
- 内置危机信号本地兜底机制，但不能替代专业援助；如需帮助请联系当地专业机构
- 使用 HeyGen / 腾讯云数智人请遵守对应服务条款与当地法律法规
