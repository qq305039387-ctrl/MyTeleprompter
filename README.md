# MyTeleprompter v8.1 (彻底修复进相机闪退 + 专业分段拍摄 + 自然质感美颜)

## v8.1 修复说明
- **根除进相机闪退（`AUGraphParser::InitializeActiveNodesInInputChain`）**：移除不支持实时麦克风输入链路的 `AVAudioUnitTimePitch`，改用 `inputMixer` 统一双声道浮点格式 + 实时安全 EQ/失真/混响处理链，100% 兼容 iOS 真机与 GitHub Actions 云端编译。
- 完整保留 v8.0 全部功能：分段拍摄（暂停 / 继续 / 撤回 / 重拍 / 自动合成）、自然分区质感美颜、连续字词+拼音防误跳声控跟随、离线拍照提字 OCR、四平台 RTMP 直播推流及极简 5 键一级侧边栏。
