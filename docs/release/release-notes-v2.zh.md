# Rerun 云服务 v2 发布说明

发布日期:2026-12-15

本产品基于开源的 [rerun](https://rerun.io)(机器人 / 具身智能领域的多模态数据可视化工具,本版本对应 rerun 0.36.0),针对火山引擎做了增强。
v2 在 [v1](release-notes-v1.zh.md) 的基础上扩充了可直接打开的数据格式和免凭证的使用方式,并把质检台拆分为独立产品。

使用方式见[使用指南](user-guide/),部署见 [02-deploy.md](02-deploy.md),验证见 [03-test.md](03-test.md)。

## 重要变更:质检台不再随本产品提供

质检台已成为独立产品,单独部署和升级,本产品不再包含它,也不再与它联动。
从 v1 升级的用户请注意以下变化:

- **viewer**:数据集行上的「质检」(Diagnose)按钮和欢迎页的「数据质检」卡片已移除。
- **从质检台「可视化」打开数据集**:不再支持由质检台代为签名读取。带 `curator_dataset=…` 参数的旧链接仍能打开,但改用部署或用户自己的火山凭证读取。
- **部署**:Helm chart 改名为 `dataverse-rerun`,只部署 ReRun(web viewer + catalog server)及其网关入口;质检台、内置 vLLM 后端和 `/curation` 路由都已从 chart 中移除。
- **升级方式**:旧的 `dataverse` release 不能原地 `helm upgrade`,需要先卸载再安装,catalog 的数据盘会保留并自动接回。步骤见 [02-deploy.md](02-deploy.md) 第 7 节。

## 新增特性

### Viewer

- **Lance 格式的 LeRobot 数据集免转换直读**:支持 lerobot-lancedb 和 lance-format 三表两种布局,打开即看。服务端秒级生成轻量索引,视频按字节范围直接读取,无需全量转换;遇到无法解析的表结构会给出明确报错。
- **MCAP 与 rrd 文件直接打开**:TOS 和 HuggingFace 的打开入口除 LeRobot 数据集外,也能打开目录下的 MCAP、rrd 文件或单个文件;MCAP 在线转换并走缓存。
- **免预配凭证,支持 STS 临时凭证**:部署可以不配置任何 AK/SK,用户进入 viewer 后在「火山凭证」对话框里输入自己的长期 AK/SK 或 STS 临时凭证,会话内记住;凭证过期后自动清除并重新询问。
- **从火山 HF 缓存打开**:直接打开公司 HuggingFace 镜像缓存桶里的 LeRobot 数据集,不需要任何凭证或 HF token。
- **数据来源面板分组**:私有桶数据集和 HF 缓存数据集分组显示,欢迎页「最近打开」标注每条记录的来源入口。

### 部署

- **零凭证部署成为默认形态**:安装时不再要求 AK/SK;需要部署级默认凭证时再补进 Secret(见 [02-deploy.md](02-deploy.md) 2.2)。

## 支持范围与已知限制

- 支持机器人 **LeRobot 数据集(v2 / v3)**、**Lance 格式的 LeRobot 数据集**,以及 **MCAP**、**rrd** 文件。
- Lance 数据集没有统一的表结构标准,目前支持上述两种布局;其他变体打开时会报错说明。
- Web viewer 运行在浏览器 Wasm 环境中,实际可用内存约 1.4 GB(单个 MCAP 文件同样受此限制),较大的数据需改用 native viewer。
- 零凭证部署下,catalog 的 `tos://` 注册仍需要一份部署级的长期凭证;训练侧的预签名直读会自动回退为经 catalog 中转。

## 文档

- [使用指南 · Viewer](user-guide/01-viewer.md)
- [使用指南 · Catalog Server](user-guide/02-catalog.md)
- [产品概述](01-overview.md) · [部署](02-deploy.md) · [验证](03-test.md)
- [v1 发布说明](release-notes-v1.zh.md)
