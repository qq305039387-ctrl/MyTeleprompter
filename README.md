# MyTeleprompter v10 Pure (纯净原生稳定版 + 后置多镜头变焦)

## v10 纯净版核心特性
1. **彻底删繁就简，回归 100% 苹果原生相机管线**：
   - 完全移除换脸、美颜、变声与手写 Metal 渲染，零 `AVAudioEngine` 音频图冲突。
   - 录像采用苹果原生 `AVCaptureVideoPreviewLayer` + `AVCaptureMovieFileOutput`（支持 1080P / 4K 超清），秒开画面、零闪退、不发热。
2. **新增后置摄像头变焦功能（适配 iPhone 15 Pro Max 三摄）**：
   - 自动调用 `builtInTripleCamera` / `builtInDualWideCamera` 虚拟镜头，支持 **0.5x / 1x / 2x / 3x / 5x** 一键平滑变焦与画面**双指捏合缩放**。
3. **保留最稳的核心刚需**：
   - 严格逐行语音跟随（自动 12–14 字分行 + 连续字词/拼音容错，绝不整段跳过）。
   - 离线拍照提字（OCR）、TXT/PDF/Word 导入、脚本文件夹管理。
   - 抖音 / 视频号 / YouTube / TikTok 原生 RTMP 直播推流（独立按需启用）。
