# 更新日志

## 1.1.1

### 视觉与图标升级
- **全新定制应用图标**：替换为融合二次元暖系角色、小蓝鲸与暖橙星芒元素的专属图标，延续应用温润极简的视觉风格。
- **双端完整适配**：同步更新 Windows 桌面端多分辨率圆角 `.ico`（16px～256px）及安装包图标，并补全 Android 全密度桌面图标与 Android 8+ 自适应图标（优化圆形与超椭圆裁切安全区，边缘柔和过渡不裁切主体）。

## 1.1.0

### 安全加固
- **API Key 安全隔离存储**：新增操作系统原生密钥库存储层（Android 端使用 Android KeyStore RSA-OAEP + AES-GCM 加密，Windows 端使用系统 DPAPI 加密），SQLite 本地数据库不再保存明文 API Key。
- **旧版数据无痛迁移**：从旧版本升级后首次启动时，自动将原有明文 Key 迁入系统安全密钥库并立即擦除数据库原列。
- **禁用 Android 自动备份**：关闭 `allowBackup` 与 `fullBackupContent`，并配置 Android 12+ 数据提取排除规则，防止本地聊天记录与配置被系统云备份同步。

### 体验与界面优化
- **Windows 端微软雅黑字体**：Windows 桌面端默认启用 `Microsoft YaHei UI`（搭配 `Microsoft YaHei` / `Segoe UI Emoji` 回退链），代码块使用 `Consolas` 并对中文注释回退微软雅黑，彻底改善中英文混排显示。
- **菜单视觉细节修复**：移除右上角更多菜单中突兀的黑色分割线，并统一优化全局弹出菜单与分割线的温润圆角配色。
- **DeepSeek 默认模型更新**：将 DeepSeek 快捷预设和默认模型提示从 `deepseek-chat` 更新为 `deepseek-flash`。

### 品牌与分发升级
- **正式更名为 DearFriend**：同步更新应用内界面标题、Windows 安装程序与窗口标题、Android 桌面名称与包名及备份文件名。
- **直出安装文件**：Windows 直接提供单文件安装程序（`windows-x64-setup.exe`），Android 同时提供 `arm64-v8a`、`armeabi-v7a`、`x86_64` 三个独立架构 APK，无需解压压缩包即可直接下载安装。

## 1.0.0

- 首个正式版本发布：支持跨平台（Windows 桌面端 + Android）极简温润风纯聊天体验、OpenAI 兼容多 API 管理、拟人化分段气泡与流式双模式、多朋友人设管理、透明长期记忆库与 JSON 本地导入导出。
