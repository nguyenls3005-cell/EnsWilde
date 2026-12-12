//
//  GestaltStore.swift
//  EnsWilde
//

import SwiftUI
import Combine
import CoreFoundation
import CommonCrypto
import MachO
import UIKit

enum MGURL {
    static let fsGestaltURL = URL(fileURLWithPath: "/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library/Caches/com.apple.MobileGestalt.plist")
    static let savedGestaltURL = URL.documentsDirectory.appendingPathComponent("OriginalGestalt.plist")
    static let savedGestaltSHA256URL = URL.documentsDirectory.appendingPathComponent("OriginalGestalt.sha256")
    static let preApplyGestaltURL = URL.documentsDirectory.appendingPathComponent("PreApplyGestalt.plist")
    static let systemVaultGestaltURL = URL(fileURLWithPath: "/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library/Caches/.erosion_factory_vault.plist")
    static let systemVaultSHA256URL = URL(fileURLWithPath: "/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library/Caches/.erosion_factory_vault.sha256")
}

enum MGRegionUnlockMode: String, CaseIterable, Identifiable {
    case fullUS = "full_us"
    case regionCodeOnly = "ll_only"
    static let defaultsKey = "mgRegionUnlockMode"
    var id: String { rawValue }
}

enum MGMsg {
    static var region: String { L("开启后默认把销售地区改为完整美版 (LL + LL/A) 并映射对应美版监管型号 (Axxxx)；你也可在下方子选项切换为「仅改区域代码 LL（保留 CH/A 后缀与双卡兼容）」。请遵守当地法律法规并自行承担使用风险。") }
    static var regionModeInfo: String { L("【地区修改模式细化说明】\n\n1. 完整美版 LL + LL/A（默认）：\n同时将区域代码改为 LL、系统销售地区改为 LL/A，并自动填入对应的美版监管型号 (Axxxx)，跨区域受限特性（海外版 Apple 智能、快门静音、健康区域特性等）一致性最完整。\n\n2. 仅改区域代码 LL（保留 CH/A 后缀与双卡兼容）：\n仅将区域代码 (RegionCode) 改为 LL，完整保留原机的销售地区后缀（如 CH/A）与原厂监管型号。既可满足基础 Apple 智能准入、让「设置 -> 关于本机」型号末尾继续显示 CH/A，也能避免国行双实体卡槽 + eSIM 机型（如 18 Pro / Pro Max）因映射无卡槽美版型号引发基带卡槽冲突。") }
    static var ipadOS: String { L("如果你当前设置了字母数字混合锁屏密码，请切勿开启此项！开启后也切勿关闭“在台前调度中显示程序坞”，否则会导致设备软砖（白苹果循环）。启用 iPadOS 界面后可能出现界面错位、部分应用不兼容等问题。") }
    static var support: String { L("请提前备份重要数据！如果某项修改未按预期生效，请勿向官方仓库提交支持请求。许多功能同时受限于设备硬件与 Apple 服务器策略，所有修改均需自行承担风险。") }
    static var mgReset: String { L("重置 MobileGestalt 将删除系统原始缓存文件并让系统在重启时重新生成。这有助于彻底清除无法还原的修改，但存在极低概率引发异常，请谨慎操作。") }
    static var liquidGlass: String { L("开启后将使用 iOS 26/27 液态玻璃 (Liquid Glass) 的低性能开销渲染模式，可降低 GPU 负载、减少机身发热并节省电量（注销或重启后生效）。") }
    static var chinaCacheUnlock: String { L("通过从本机内存加载的系统库 (libMobileGestalt.dylib) 实时动态解析二进制 CacheData 槽位偏移，将国行底层限制标记 green-tea 设为 false、not-green-tea 设为 true。\n\n• 可在所有国行设备上解锁 FaceTime 音频（语音通话）与 AI 底层区域准入；\n• 在自带物理 eSIM 芯片的国行机型（如 iPhone Air、iPhone 18 系列等内置 eUICC 芯片机型）上，可解除系统层针对境外 eSIM 的地理围栏拦截（注：常规纯双实体卡槽国行主板物理空焊 eUICC 芯片，无法通过纯软件写入虚拟卡）。\n\n⚠️ 注意：在 iOS 26/27 中，国行特有的单应用三态联网菜单（“关闭 / 无线局域网 / 无线局域网与蜂窝数据”）同样受 green-tea 标记控制。即使保持下方“无线局域网改 Wi-Fi”关闭，开启本项解除国行底层限制后，系统网络权限也会切换为国际版“蜂窝数据”独立开关模式（关闭本项并重启即可随时原样恢复）。\n\n安全策略：仅当本机 CacheUUID、总长度、有效位及填充字节 100% 匹配通过时才允许修改；应用后请手动重启手机生效。") }
    static var wapiToWifi: String { L("通过本机系统库实时动态解析 wapi 布尔槽位偏移并设为 false，将系统“设置”与控制中心里的“无线局域网”统一显示为国际版的“Wi-Fi”。\n\n⚠️ 重要提示：开启后将会【丢失国行特有的“不允许联网”功能】（即“使用无线局域网与蜂窝网络的 App”中的“关闭”选项）！国际版逻辑仅允许单独关闭“蜂窝数据”，无法禁止单个应用使用 Wi-Fi 联网（如第三方输入法或离线应用将无法彻底断网），同时“启用 WAPI”开关也会隐藏。\n\n如需保留应用“不允许联网”权限控制，请保持此项关闭；若已开启，关闭此开关重新应用并手动重启手机即可原样恢复。") }
    static var intInstall: String { L("此选项将启用部分遗留在正式版 iOS 中的 Apple 内部调试特性。注意：开启后可能会影响部分正常功能（如无法从 App Store 重新安装自带系统应用），且与 Apple 智能互斥。") }
    static var intBuild: String { L("此开关主要用于在“设置”应用中显示内部存储调试信息。在部分设备（尤其是 iPadOS）上可能引发兼容性问题。") }
    static var appleIntellInfo: String { L("为不支持 Apple 智能的旧机型开启端侧生成式 AI 总开关 (DeviceSupportsGenerativeModelSystems)，并自动同步解锁以下 2 项在旧芯片上默认关闭的子能力标记：\n\n• 相册“消除”功能 (Photos Clean Up)\n• 备忘录“手写体合成” (Handwriting Synthesis)\n\n注：旧机型若需实际下载端侧 AI 模型，通常还需配合下方的“机型伪装”与上方的“解除地区限制”使用（修改后请手动重启手机生效）。") }
    static var advAppleIntell: String { L("【防呆护栏警告】真机（iPhone 15 Pro Max · iPhone16,2 与 iPhone 18 Pro Max · iPhone19,7）底层探针交叉核验确认：iOS 27 音频智能 (rb2tKZxlj0Gm2tBmUQSLqQ，槽位 #178) 在 iPhone / iPad 原厂设备树中默认均为 false（0x00），而个人实时翻译 (M1n2sAqf33NAOgZRGxQYBA，槽位 #266) 在所有原生支持 Apple 智能的 iPhone（iPhone 15 Pro 及以上机型）上原厂已自动开启为 true（0x01）。\n\n⚠️ 在 iPhone / iPad 上强行开启非原生的 Audio Intelligence (#178)，或误将原生 AI 机型的 Personal Translator (#266) 设为 false，均会导致系统 GenerativeModels / ModelCatalog 管线校验瞬间断路——直接造成照片【高质量消除、扩图、重构】与【相机 Siri】0 秒瞬间报错！\n\n常规通话录音、语音备忘录转写与系统翻译均由主 AI 开关完整支持。安全护栏已自动校准本机原厂基线（原生 AI 机型锁定 #266=true、#178=false）；若此前受旧版本影响出现槽位偏差，点击顶部体检卡片「一键配齐 / 修复」（或关闭此开关）并应用冷重启即可彻底恢复。") }
    static var audioMixInfo: String { L("通过本机系统库实时动态解析 CameracinematicAudioTrackRendering (aVL5GE3tx0LSCI/ErfrJGA) 二进制 CacheData 布尔槽位并设为 true，解锁相册与相机视频编辑中的“混音 (Audio Mix)”功能，支持“标准 / 语音突显 / 录音棚 / 电影效果”四档人声与环境音分离混音（应用后请手动重启手机生效）。") }
    static var spatialAudioInfo: String { L("通过本机系统库实时动态解析 spatial-audio-recording 与 spatial-facetime-audio 二进制 CacheData 布尔槽位并同步设为 true，解锁相机视频录制时的 3D 空间音频拾音及 FaceTime 通话空间声场渲染能力（应用后请手动重启手机生效）。") }
    static var spatialFaceTimeInfo: String { L("通过本机系统库实时动态解析 spatial-facetime-audio (/EVOCjM/Nmb2roP5ebtEFA) 二进制 CacheData 布尔槽位并设为 true，解锁 FaceTime 通话期间的 3D 空间声场渲染能力（纯软件声学渲染，支持 iPhone 15 Pro 及更早机型，不影响语音备忘录录音，应用后请手动重启手机生效）。") }
    static var spatialAudioRecInfo: String { L("通过本机系统库实时动态解析 spatial-audio-recording (X6NGcYcvHmbqlR8hLXASJA) 二进制 CacheData 布尔槽位，控制相机 3D 空间音频拾音与语音备忘录“录音室 (Studio)”四声道录制模式。\n\n⚠️ 防呆说明：该功能物理依赖 iPhone 16 系列起的四麦克风录音棚声学阵列硬件（支持机型出厂已原生开启）。在三麦克风旧机型（如 iPhone 15 Pro 及更早机型）上强行开启，会导致“语音备忘录”出现无效的“录音室”选项，选择该档位点击录音会因四声道硬件初始化失败立即中断。因此非四麦克风机型已默认防呆锁定关闭（若此前在旧版本开启过，直接关闭本开关并应用重启即可恢复）。") }
    static var responsiveShutterInfo: String { L("通过本机系统库实时动态解析 ResponsiveShutter (gQDt76Te0SPw7N8oTLrBFw) 二进制 CacheData 布尔槽位并设为 true，降低相机按下快门至成像管线的触发延迟，实现手指按下瞬间零延迟抓拍（应用后请手动重启手机生效）。") }
    static var hypertensionInfo: String { L("通过本机系统库实时动态解析 HypertensionNotifications (4fh9efw4o1yaFqkXNCXoeA) 二进制 CacheData 布尔槽位并设为 true，开启“健康”App 中的血压偏高趋势评估、风险通知与测量记录向导页面（应用后请手动重启手机生效）。") }
    static var callScreeningGuide: String { L("【普通话“询问来电原因”与海外 Apple 智能黄金共存方案（测试特性）】\n\nApple 对来电筛选施加了基于系统“地区 (Locale)”的语音过滤：若系统地区设为“美国”会丢失中文普通话来电询问；若保持“中国大陆”则会阻断 Apple 智能。\n\n唯一实测完美共存四步配置：\n1. MobileGestalt：在本页开启“解除地区限制 (LL / LL/A)”并填写对应美版监管型号；\n2. 系统设置 -> 通用 -> 语言与地区：“地区”改为【台湾】，首选语言第一项保持【简体中文】；\n3. 系统设置 -> Apple 智能与 Siri：Siri 语言设为【中文（普通话 - 中国大陆）】；\n4. 分流规则：guzzoni.apple.com 与 *.siri.apple.com 必须走【DIRECT 直连 + 真实 IP (always-real-ip)】防 Siri 报错，仅将 apple-relay.apple.com、gspe1-ssl.ls.apple.com 与 OpenAI 走美区节点（可在“跨容器应用共享组中心”一键导出 Surge 模块）。") }
    static var expNotice: String { L("【测试特性提示】本分组所有开关均通过运行时从本机 libMobileGestalt.dylib 实时解析真实 CacheData 布尔槽位（QType=11）并在写前校验 CacheUUID、字节总长与槽位有效位。因不同机型的底层 ISP、传感器或地区守护进程（eligibilityd）支持程度存在差异，部分功能在缺乏物理硬件时仅解锁系统 UI 入口。应用后请【手动重启手机】验证效果，随时可关闭或还原备份。") }
    static var expShutterMuteInfo: String { L("【测试特性】传统 RegionalBehaviorShutterClick 为只读动态探针（slot = -1），直接写 CacheExtra 无效。本开关组合修改 3 个真实 CacheData 布尔槽位：\n• DeviceSupportsRegionalCameraShutterRelaxation = true\n• KeyboardMutePreservesRegionalShutterClickBehavior = false\n• ...ForLegacyDevices = false\n可在无需更改整机销售地区的前提下，尝试解除日版 (J/A) 与韩版 (KH/A) 机型的强制相机快门音（应用后请手动重启手机生效）。") }
    static var expStudioMicsInfo: String { L("【测试特性】开启高低功耗双阵列麦克风并发拾音槽位 DeviceSupportsConcurrentHPLPMics (dI30ovtFUIeLioNQKDMbGQ)，为语音备忘录录音棚伴奏叠录与多轨人声分离提供底层硬件能力标记（需麦克风 DSP 支持，重启生效）。") }
    static var expPhotoToneInfo: String { L("【测试特性】同步开启 PhotosLocalLight、ToneMapping 与 HDRDeferredProcessing 三个影像后期管线布尔槽位，增强相册局部光影重绘、新一代色调映射与深度 HDR 延迟渲染能力（重启生效）。") }
    static var expSpatialStereoInfo: String { L("【测试特性】同步开启 SpatialOverCapture、StereoAudioRecording 与 P3ColorspaceVideoRecording 三个视频捕获槽位，解锁超取景框空间视角重构、立体声拾音及 P3 广色域视频编码支持（重启生效）。") }
    static var expCamControlInfo: String { L("【测试特性】同步开启 CameraButtonCapability、TouchSensitiveCameraControl、HardwareDetents 与 CameraHaptics 四个交互槽位，解锁完整的“设置 -> 相机 -> 相机控制”电容轻按/滑动变焦配置面板（无物理按键机型仅展示设置面板，重启生效）。") }
    static var expLegacyBatteryInfo: String { L("【测试特性】开启 DeviceShowsBatteryModelInformationLegacyHW 与 DynamicEndOfChargeLegacyHW 槽位，在旧款 iPhone / iPad 的“设置 -> 电池 / 关于本机”中尝试展示电池生产日期、首次使用时间与精确充电循环次数（重启生效；亦可使用本工具“物理电池与温控遥测”模块直读底层数据）。") }
    static var expHighLumAODInfo: String { L("【测试特性】同步开启 HighLuminanceAlwaysOnDisplay 与 AlwaysOnDisplayFlipbook 槽位，解锁户外高亮全天候显示策略与低功耗翻页帧缓冲渲染（注：非 LTPO 屏幕开启 AOD 会增加待机耗电，重启生效）。") }
    static var expCarPlay2Info: String { L("【测试特性】开启 DeviceSupportsCarPlay2 (PR+xeEtTAiUN0R25+EYGfw) 槽位，启用新一代多屏全液晶仪表接管 CarPlay Ultra 车载协议支持（重启生效）。") }
    static var expTouch120Info: String { L("【测试特性】开启 TouchDelivery120Hz (2OK50OGmkXM1ospsh766WQ) 槽位，向系统启用 120Hz 触控采样事件投递管线（注：60Hz 物理屏幕面板无法突破 60fps 画面刷新率，仅作用于触控采样投递层，重启生效）。") }
    static var expHearingAidInfo: String { L("【测试特性】同步开启 hearingaid-audio-equalization、hearingaid-low-energy-audio 与 hearingaid-power-reduction 三个连续布尔槽位，配合 AirPods Pro 2 / 3 尝试解锁听力健康均衡与临床助听器辅助能力（部分地区仍受 eligibilityd 医疗围栏限制，重启生效）。") }
    static var expSleepApneaInfo: String { L("【测试特性】开启 DeviceSupportsBreathingDisturbancesMeasurements (e0HV2blYUDBk/MsMEQACNA) 槽位，解锁“健康 -> 呼吸 -> 呼吸紊乱”睡眠呼吸暂停风险趋势评估页面（需配合 Apple Watch 睡眠监测数据，重启生效）。") }
    static var expUSBloodOxygenInfo: String { L("【测试特性】将 DeviceSupportsUSLegallyCompliantBloodOxygen (E4vGMChwcVRKD8hMVxnRvg) 槽位设为 false，解除美版 (LL/A) 设备因专利禁令触发的软件层血氧测量屏蔽（国行机型原生已为 false 无需开启，重启生效）。") }
    static var expWorkoutUltraInfo: String { L("【测试特性】同步开启 WorkoutUltraMode 与 DeviceSupportsTimeInDaylight 槽位，解锁极限户外运动辅助模式与健康“日光下时间”环境光监测统计入口（重启生效）。") }
    static var expSiriHubInfo: String { L("【防呆护栏警告】真机实测表明：DeviceSupportsSiriHub (waGD2UTpntjbDXD1r3oALQ) 属于带屏家居中枢硬件 (HomeAccessory / HomePad) 专属路由标记。\n\n⚠️ 在 iPhone / iPad 上开启会导致 assistantd 请求不存在的 SiriHub 模型资产，使 Apple 智能无限卡死在“正在添加 Siri 支持内容，更新完成前，Siri 将无法使用”！\n\n安全护栏已默认锁定禁止在 iPhone / iPad 上新开启此项；如果你在旧版本曾开启过此开关，可直接关闭此项（或使用顶部 Apple 智能体检卡片一键修复）并手动重启手机即可恢复正常。") }
    static var spoofUseless: String { L("伪装设备型号可能会导致面容 ID (Face ID) 等硬件功能失效！你的设备硬件本身已原生支持 Apple 智能，无需修改此项（国行设备只需开启上方“解除地区限制”即可）。") }
    static var spoofAI: String { L("对于不支持 Apple 智能的旧机型，仅开启开关无法下载端侧 AI 模型，还需伪装为支持的机型；但伪装机型可能导致面容 ID 失效。取消机型伪装后，请勿再次进入“设置 -> Apple 智能与 Siri”页面。") }
    static var subtype: String { L("仅在你想调整灵动岛纵向位置或屏幕分辨率特征时才修改设备子类型 (Subtype)。如需在非灵动岛机型开启灵动岛，请配合下方的“启用灵动岛”开关使用！") }
    static var mgResetComp: String { L("已移除当前 MobileGestalt 缓存并将旧备份安全归档。请立即【手动重启你的设备】，系统将在开机时从硬件熔丝重新生成 100% 纯净的原厂参数。") }
    static var revertComp: String { L("已通过 SHA-256 与物理落盘校验恢复本机原厂备份，并已同步清空本地自定义开关残留。建议【手动重启一次手机】以确保所有底层参数彻底复原。") }
    static var revertConfirm: String { L("即将执行本机原厂参数恢复：\n\n1. 严格核对原厂备份的 SHA-256 摘要、系统版本、CacheUUID 与真实硬件型号；\n2. 通过无零字节窗口原位刷盘 (pwrite + F_FULLFSYNC) 恢复 MobileGestalt 并读回验证；\n3. 同步复位本地自定义键值、自定义机型名与越界门禁开关，杜绝残留回写。") }
    static var globalFactoryRestoreConfirm: String { L("即将执行全模块一键恢复原机出厂参数：\n\n1. 恢复并校验本机 MobileGestalt 原厂备份（含 SHA-256 与物理刷盘验证）；\n2. 清除锁屏底部文字、设备资产铭牌及第三方伪监管残留（自动保护真实企业 MDM）；\n3. 清理自定义拨号键盘缓存并复位所有本地偏好状态。") }
    static var mgResetSavWarn: String { L("重新生成原始备份前，请确保当前已还原所有修改，否则当前处于开启状态的修改会被写入新的原始备份中！") }
    static var hidTweakWarn: String { L("显示被隐藏的修改项后，你将能看到当前机型本已原生支持或不兼容的底层开关。盲目改动可能导致功能异常甚至数据丢失！") }
}

enum MGKey {
    static let ipadosCacheEx = [
        "uKc7FPnEO++lVhHWHFlGbQ", "mG0AnH/Vy1veoqoLRAIgTA", "UCG5MkVahJxG1YULbbd5Bg",
        "ZYqko/XM5zD3XBfN5RmaXA", "nVh/gwNpy7Jv1NOk00CMrw", "qeaj75wk3HF4DwQ8qbIi7g"
    ]
    static let deviceClassNumber = "mtrAoWJ3gsq+I90ZnQ0vQw"
    static let island = "YlEtTtHlNesRBMal1CqRaA"
    static let AOTime = "j8/Omm6s1lsmTDFsXjsBfA"
    static let AOD = "2OOJf1VhaM7NxfRok3HbWQ"
    static let AODVibrancy = "ykpu7qyhqFweVMKtxNylWA"
    static let liquidGlassLowPower = "SAGvsp6O6kAQ4fEfDJpC4Q"
    static let chargeLim = "37NVydb//GP/GrhuTN+exg"
    static let bootChime = "QHxt+hGLaBPbQJbXiUJX3w"
    static let intInstall = "EqrsVvjcYDdxHBiQmGhAWw"
    static let intBuild = "LBJfwOEzExRxzlAnSuI7eg"
    static let srd = "XYlJKKkj2hztRP1NWWnhlw"
    static let appIntell = "A62OafQ85EJAiiqKn4agtg"
    static let photosCleanUp = "XNCjqOupLM/S8fNyxRNQTA"
    static let handwritingSynth = "YgYIIViDt1kgzyIsIV61vA"
    static let appIntellAllKeys = ["A62OafQ85EJAiiqKn4agtg", "XNCjqOupLM/S8fNyxRNQTA", "YgYIIViDt1kgzyIsIV61vA"]
    static let audioIntell = "rb2tKZxlj0Gm2tBmUQSLqQ"
    static let personalTranslator = "M1n2sAqf33NAOgZRGxQYBA"
    static let advAppIntellKeys = ["rb2tKZxlj0Gm2tBmUQSLqQ", "M1n2sAqf33NAOgZRGxQYBA"]
    static let advAppIntellRules: [MGSlotRule] = [
        MGSlotRule(key: "rb2tKZxlj0Gm2tBmUQSLqQ", targetValue: true, required: false),
        MGSlotRule(key: "M1n2sAqf33NAOgZRGxQYBA", targetValue: true, required: false)
    ]
    static let regionCode = "h63QSdBCiT/z0WU6rdQv6Q"
    static let regionInfo = "zHeENZu+wbg7PUprwNwBWg"
    static let regionSysconfig = "yK+xavymRGZ3xWc1tb8XDg"
    static let regModelNumber = "97JDvERpVwO+GHtthIh7hA"
    static let audioMix = "aVL5GE3tx0LSCI/ErfrJGA"
    static let spatialAudioRec = "X6NGcYcvHmbqlR8hLXASJA"
    static let spatialFaceTimeAudio = "/EVOCjM/Nmb2roP5ebtEFA"
    static let spatialAudioAllKeys = ["X6NGcYcvHmbqlR8hLXASJA", "/EVOCjM/Nmb2roP5ebtEFA"]
    static let responsiveShutter = "gQDt76Te0SPw7N8oTLrBFw"
    static let hypertensionNotif = "4fh9efw4o1yaFqkXNCXoeA"
    static let mediaHealthAllKeys = ["aVL5GE3tx0LSCI/ErfrJGA", "X6NGcYcvHmbqlR8hLXASJA", "/EVOCjM/Nmb2roP5ebtEFA", "gQDt76Te0SPw7N8oTLrBFw", "4fh9efw4o1yaFqkXNCXoeA"]
    static let crashDet = "HCzWusHQwZDea6nNhaKndw"
    static let pwm = "6IejgN+1Fmu5/QrZFOIeNw"
    static let appPencil = "yhHcB0iH0d1XzPO/CFd3ow"
    static let camButton = "CwvKxM2cEogD3p+HYgaW0Q"
    static let grapPefr = "oOV1jhJbdV3AddkcCg0AEA"
    static let actButton = "cT44WE1EohiwRzhsZ8xEsw"
    static let tapToWake = "yZf3GTRMGTuwSV/lD7Cagw"
    static let stageMgr = "qeaj75wk3HF4DwQ8qbIi7g"
    static let deviceClass = "+3Uf0Pm5F8Xy7Onyvko0vA"
    static let artwork = "oPeik/9e8lQWMszEjbPzng"
    static let productType = "h9jDsbgj7xIVeIQ8S3/X3Q"
    static let modelNameOuter1 = "Z/dqyWS6OZTRy10UcmUAhw"
    static let modelNameOuter2 = "bbtR9jQx50Fv5Af/affNtA"
    static let shutterRelaxation = "P4ZJVy/zYuLy4ejRKP+0DA"
    static let shutterKeyboardMutePreserve = "bGUN8lS6sYzy3xhePubp8A"
    static let shutterLegacyMutePreserve = "Bim3FC83Te8QX1kfSpqYKQ"
    static let concurrentHPLPMics = "dI30ovtFUIeLioNQKDMbGQ"
    static let photosLocalLight = "m9ORTKMgu9A+zF+A61Zz5A"
    static let toneMapping = "Lcu6Zck+C/+AMO8qULacDw"
    static let hdrDeferredProcessing = "JkZlE8z9YwHjE1hnbMhcgA"
    static let spatialOverCapture = "SjQQ07G8UacM7E69G7dPbg"
    static let stereoAudioRec = "YlK+0xmxNWhNn/+r8SM8kA"
    static let p3VideoRec = "1eBwtCIwbIDdC80wiyzfow"
    static let touchSensitiveCamControl = "lyJZrSDc8J8eQ5Zb7A1Rvw"
    static let hardwareDetents = "V9pLLbPQhyb75bbdTioZVw"
    static let cameraHaptics = "XriAxQ+JY1z5nt5f3ftXVw"
    static let legacyBatteryInfo = "Rq0MF/w+gXM66Ii4fkWOzg"
    static let legacyDynamicEndOfCharge = "nfR1IphTGCaoFNu3NrCtWQ"
    static let highLuminanceAOD = "7brdL5xrEUWnlF9C0kdg5A"
    static let aodFlipbook = "aoJSd/MXk7M40NgXTM6x+g"
    static let carPlay2 = "PR+xeEtTAiUN0R25+EYGfw"
    static let touchDelivery120Hz = "2OK50OGmkXM1ospsh766WQ"
    static let hearingAidEQ = "SMgTCc2v9AU2ziIHRX8qww"
    static let hearingAidLE = "RyXm3yMC4ejlFvwlEI509w"
    static let hearingAidPowerRed = "u+c0R+31Df4SUTHrICQkTg"
    static let breathingDisturbances = "e0HV2blYUDBk/MsMEQACNA"
    static let usBloodOxygen = "E4vGMChwcVRKD8hMVxnRvg"
    static let workoutUltra = "fu+4kyf8VcMBtgbMyJlLtg"
    static let timeInDaylight = "8gVfz9/8R1OtWBBtI0o/+Q"
    static let siriHub = "waGD2UTpntjbDXD1r3oALQ"
    static let onDeviceSiri = "O/7gbXWA5X2IRPVtDRU+bw"
    static let modelPruning = "m4xs4mhvxnAopYrApoLDMw"
}

struct MGSlotRule {
    let key: String
    let targetValue: Bool
    let required: Bool
}

struct MGOriginalBackupMetadata: Codable {
    let sha256: String
    let savedAt: Date
    let machineName: String
    let systemVersion: String
    let cacheUUID: String?
    let cacheVersion: String?
}

@discardableResult
func mgSaveOriginalBackupWithDigest(_ data: Data) throws -> MGOriginalBackupMetadata {
    let digest = mgSHA256Hex(data)
    let dict = NSDictionary(mgPlistData: data)
    let meta = MGOriginalBackupMetadata(
        sha256: digest,
        savedAt: Date(),
        machineName: currentOriginalMachineName(),
        systemVersion: UIDevice.current.systemVersion,
        cacheUUID: dict?["CacheUUID"] as? String,
        cacheVersion: dict?["CacheVersion"] as? String
    )
    try data.write(to: MGURL.savedGestaltURL, options: .atomic)
    try Data(digest.utf8).write(to: MGURL.savedGestaltSHA256URL, options: .atomic)
    let metaData = try JSONEncoder().encode(meta)
    try metaData.write(to: MGURL.savedGestaltURL.deletingLastPathComponent().appendingPathComponent("OriginalGestalt.meta.json"), options: .atomic)
    return meta
}

func mgLoadSavedOriginalMetadata() -> MGOriginalBackupMetadata? {
    let url = MGURL.savedGestaltURL.deletingLastPathComponent().appendingPathComponent("OriginalGestalt.meta.json")
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(MGOriginalBackupMetadata.self, from: data)
}

func mgVerifySavedOriginalIntegrity() -> Bool {
    guard FileManager.default.fileExists(atPath: MGURL.savedGestaltURL.path),
          let data = try? Data(contentsOf: MGURL.savedGestaltURL),
          !data.isEmpty else { return false }
    let actualDigest = mgSHA256Hex(data)
    if let shaData = try? Data(contentsOf: MGURL.savedGestaltSHA256URL),
       let expected = String(data: shaData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
       !expected.isEmpty {
        return actualDigest.caseInsensitiveCompare(expected) == .orderedSame
    }
    return true
}

func mgSHA256Hex(_ data: Data) -> String {
    var ctx = CC_SHA256_CTX()
    CC_SHA256_Init(&ctx)
    _ = data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress, data.count > 0 else { return }
        CC_SHA256_Update(&ctx, base, CC_LONG(data.count))
    }
    var hash = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
    CC_SHA256_Final(&hash, &ctx)
    var hex = String()
    hex.reserveCapacity(hash.count * 2)
    for b in hash {
        hex.append(String(format: "%02x", b))
    }
    return hex
}

private func mgPlistContainsSpoofOrCustomState(_ dict: NSDictionary) -> Bool {
    let extra = dict["CacheExtra"] as? NSDictionary
    let currentHW = currentOriginalMachineName()
    if let pt = extra?[MGKey.productType] as? String, !pt.isEmpty, pt != currentHW {
        return true
    }
    if let art = extra?[MGKey.artwork] as? NSDictionary {
        if let desc = art["ArtworkDeviceProductDescription"] as? String, !desc.isEmpty {
            return true
        }
        if art["ArtworkDeviceSubType"] != nil {
            return true
        }
    }
    return false
}

func mgHasSyncedSystemVault() -> Bool {
    let fm = FileManager.default
    guard fm.fileExists(atPath: MGURL.systemVaultGestaltURL.path),
          let vaultData = try? Data(contentsOf: MGURL.systemVaultGestaltURL),
          !vaultData.isEmpty else { return false }
    if let shaData = try? Data(contentsOf: MGURL.systemVaultSHA256URL),
       let expected = String(data: shaData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
       !expected.isEmpty {
        guard mgSHA256Hex(vaultData).caseInsensitiveCompare(expected) == .orderedSame else { return false }
    }
    if let dict = NSDictionary(mgPlistData: vaultData), mgPlistContainsSpoofOrCustomState(dict) {
        return false
    }
    return true
}

func mgSyncSystemVaultIfClean(data: Data) {
    let fm = FileManager.default
    let dir = MGURL.systemVaultGestaltURL.deletingLastPathComponent().path
    _ = wq.grantAccess(path: dir)
    if fm.fileExists(atPath: MGURL.systemVaultGestaltURL.path),
       let existing = try? Data(contentsOf: MGURL.systemVaultGestaltURL),
       let existingDict = NSDictionary(mgPlistData: existing),
       !mgPlistContainsSpoofOrCustomState(existingDict) {
        if let shaData = try? Data(contentsOf: MGURL.systemVaultSHA256URL),
           let expected = String(data: shaData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !expected.isEmpty,
           mgSHA256Hex(existing).caseInsensitiveCompare(expected) == .orderedSame {
            return
        }
    }
    guard let dict = NSDictionary(mgPlistData: data), !mgPlistContainsSpoofOrCustomState(dict) else { return }
    let digest = mgSHA256Hex(data)
    try? data.write(to: MGURL.systemVaultGestaltURL, options: .atomic)
    try? Data(digest.utf8).write(to: MGURL.systemVaultSHA256URL, options: .atomic)
}

func mgEnsureOriginalBackupWithVault(liveData: Data) throws -> MGOriginalBackupMetadata {
    let fm = FileManager.default
    if let liveDict = NSDictionary(mgPlistData: liveData), !mgPlistContainsSpoofOrCustomState(liveDict) {
        mgSyncSystemVaultIfClean(data: liveData)
    }
    if fm.fileExists(atPath: MGURL.savedGestaltURL.path),
       mgVerifySavedOriginalIntegrity(),
       let existingData = try? Data(contentsOf: MGURL.savedGestaltURL),
       let existingDict = NSDictionary(mgPlistData: existingData),
       !mgPlistContainsSpoofOrCustomState(existingDict) {
        if let meta = mgLoadSavedOriginalMetadata(), meta.sha256 == mgSHA256Hex(existingData) {
            return meta
        }
        return try mgSaveOriginalBackupWithDigest(existingData)
    }
    if mgHasSyncedSystemVault(), let vaultData = try? Data(contentsOf: MGURL.systemVaultGestaltURL) {
        return try mgSaveOriginalBackupWithDigest(vaultData)
    }
    return try mgSaveOriginalBackupWithDigest(liveData)
}

func currentOriginalMachineName() -> String {
    let saved = UserDefaults.standard.string(forKey: "ogMachineName") ?? ""
    if !saved.isEmpty { return saved }
    let live = MobileGestaltView.machineName()
    UserDefaults.standard.set(live, forKey: "ogMachineName")
    return live
}

private func mgIsIPadOSLikeMode(_ dict: NSDictionary) -> Bool {
    guard let ce = dict["CacheExtra"] as? NSDictionary else { return false }
    if let dcn = ce[MGKey.deviceClassNumber] as? NSNumber, dcn.intValue == 3 { return true }
    if let dc = ce[MGKey.deviceClass] as? String, dc.caseInsensitiveCompare("iPad") == .orderedSame { return true }
    if let mode = ce["uKc7FPnEO++lVhHWHFlGbQ"] as? NSNumber, mode.intValue != 0 { return true }
    return false
}

func isAppleIntellHD() -> Bool {
    let current = MobileGestaltView.machineName()
    let original = currentOriginalMachineName()
    let activeName = (current != original && !current.isEmpty) ? current : original
    let aiSupportedModels: Set<String> = [
        "iPhone16,1", "iPhone16,2",
        "iPhone17,1", "iPhone17,2", "iPhone17,3", "iPhone17,4", "iPhone17,5",
        "iPhone18,1", "iPhone18,2", "iPhone18,3", "iPhone18,4", "iPhone18,5",
        "iPhone19,1", "iPhone19,2", "iPhone19,3", "iPhone19,4", "iPhone19,5", "iPhone19,6", "iPhone19,7", "iPhone19,8",
        "iPad16,3", "iPad16,4", "iPad16,5", "iPad16,6"
    ]
    return aiSupportedModels.contains(activeName)
}

func isSpatialAudioQuadMicSupported() -> Bool {
    let current = MobileGestaltView.machineName()
    let original = currentOriginalMachineName()
    let activeName = (current != original && !current.isEmpty) ? current : original
    let quadMicModels: Set<String> = [
        "iPhone17,1", "iPhone17,2", "iPhone17,3", "iPhone17,4", "iPhone17,5",
        "iPhone18,1", "iPhone18,2", "iPhone18,3", "iPhone18,4", "iPhone18,5",
        "iPhone19,1", "iPhone19,2", "iPhone19,3", "iPhone19,4", "iPhone19,5", "iPhone19,6", "iPhone19,7", "iPhone19,8"
    ]
    return quadMicModels.contains(activeName)
}

func isAppleIntelligenceDevice() -> Bool {
    if #available(iOS 18.1, *) { return true }
    return false
}

class GestaltStore: ObservableObject {
    static let shared = GestaltStore()
    @Published var mgCurrentDict: NSMutableDictionary = NSMutableDictionary()
    @Published var lastResolutionError: MGCacheResolutionError? = nil
    @Published var lastResolutionReport: String = ""

    static func loadMutableDict(from url: URL) -> NSMutableDictionary? {
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data,
                  options: [.mutableContainersAndLeaves],
                  format: nil
              ) as? NSMutableDictionary else {
            return nil
        }
        return plist
    }

    private func ensureCacheExtraContainer() -> NSMutableDictionary {
        if let existing = mgCurrentDict["CacheExtra"] as? NSMutableDictionary {
            return existing
        }
        let created = NSMutableDictionary()
        mgCurrentDict["CacheExtra"] = created
        return created
    }

    var cacheExtra: NSMutableDictionary {
        ensureCacheExtraContainer()
    }

    init() {
        let fm = FileManager.default
        let cacheDir = MGURL.fsGestaltURL.deletingLastPathComponent().path
        _ = wq.grantAccess(path: cacheDir)

        var loadedFromLive = false
        if fm.fileExists(atPath: MGURL.fsGestaltURL.path),
           let liveData = try? Data(contentsOf: MGURL.fsGestaltURL),
           !liveData.isEmpty,
           let liveDict = NSMutableDictionary(mgPlistData: liveData) {
            mgCurrentDict = liveDict
            loadedFromLive = true
            _ = try? mgEnsureOriginalBackupWithVault(liveData: liveData)
            if !fm.fileExists(atPath: MGURL.preApplyGestaltURL.path) {
                try? liveData.write(to: MGURL.preApplyGestaltURL, options: .atomic)
            }
        }

        if !loadedFromLive {
            if fm.fileExists(atPath: MGURL.savedGestaltURL.path) {
                loadFromPlist(url: MGURL.savedGestaltURL)
            } else if fm.fileExists(atPath: MGURL.fsGestaltURL.path) {
                loadFromPlist(url: MGURL.fsGestaltURL)
            }
        }

        if mgCurrentDict.count > 0 {
            let savedOrig = NSDictionary(contentsOf: MGURL.savedGestaltURL)
            MGCacheDataCoordinator.shared.recordBaselineIfNeeded(liveDict: mgCurrentDict, savedOriginalDict: savedOrig)
            refreshCacheDataResolution()
        }
    }

    @discardableResult
    func refreshCacheDataResolution() -> Result<MGCacheDataLayout, MGCacheResolutionError> {
        let savedOrig = NSDictionary(contentsOf: MGURL.savedGestaltURL)
        MGCacheDataCoordinator.shared.recordBaselineIfNeeded(liveDict: mgCurrentDict, savedOriginalDict: savedOrig)
        let result = MGCacheDataCoordinator.shared.libraryLayout()
        switch result {
        case .success:
            lastResolutionError = nil
        case .failure(let err):
            lastResolutionError = err
        }
        lastResolutionReport = MGCacheDataCoordinator.shared.diagnosticReport(for: mgCurrentDict)
        return result
    }

    var isCacheDataResolvedAndSafe: Bool {
        if case .success = MGCacheDataCoordinator.shared.resolveValidated(for: mgCurrentDict) {
            return true
        }
        return false
    }

    var isWapiSlotResolvedAndSafe: Bool {
        if case .success = MGCacheDataCoordinator.shared.resolveValidated(for: mgCurrentDict, checkWapiSlot: true) {
            return true
        }
        return false
    }

    private func setBinarySlotValue(slotIndex: Int, enabled: Bool) -> Bool {
        guard var cacheData = mgCurrentDict["CacheData"] as? Data else { return false }
        let valOff = slotIndex * 8
        let validOff = cacheData.count / 9 * 8 + slotIndex
        guard validOff < cacheData.count, valOff + 8 <= cacheData.count else { return false }
        guard cacheData[validOff] == 1 else { return false }
        for pad in (valOff + 1)..<(valOff + 8) {
            guard cacheData[pad] == 0 else { return false }
        }
        cacheData[valOff] = enabled ? 1 : 0
        mgCurrentDict["CacheData"] = cacheData
        return true
    }

    private func readBinarySlotValue(slotIndex: Int) -> Bool? {
        guard let cacheData = mgCurrentDict["CacheData"] as? Data else { return nil }
        let valOff = slotIndex * 8
        let validOff = cacheData.count / 9 * 8 + slotIndex
        guard validOff < cacheData.count, valOff + 8 <= cacheData.count, cacheData[validOff] == 1 else { return nil }
        return cacheData[valOff] != 0
    }

    func isFeatureSlotSupported(_ key: String) -> Bool {
        guard case .success(let layout) = refreshCacheDataResolution(),
              let slotIdx = layout.featureSlotIndices[key],
              let cacheData = mgCurrentDict["CacheData"] as? Data else { return false }
        return layout.validateSingleBooleanSlot(slotIdx, in: cacheData)
    }

    func featureSlotState(forKey key: String) -> Bool? {
        guard case .success(let layout) = refreshCacheDataResolution(),
              let slotIdx = layout.featureSlotIndices[key] else { return nil }
        return readBinarySlotValue(slotIndex: slotIdx)
    }

    func setFeatureSlotState(forKey key: String, enabled: Bool) -> Bool {
        guard case .success(let layout) = refreshCacheDataResolution(),
              let slotIdx = layout.featureSlotIndices[key] else { return false }
        let ok = setBinarySlotValue(slotIndex: slotIdx, enabled: enabled)
        if ok { objectWillChange.send() }
        return ok
    }

    func applySlotRules(_ rules: [MGSlotRule]) -> Result<Void, MGCacheResolutionError> {
        switch refreshCacheDataResolution() {
        case .failure(let err):
            return .failure(err)
        case .success(let layout):
            for rule in rules {
                guard let slotIdx = layout.featureSlotIndices[rule.key] else {
                    if rule.required {
                        return .failure(.invalidTargetDescriptor("Required slot \(rule.key) not found in system library."))
                    }
                    continue
                }
                if rule.required {
                    guard setBinarySlotValue(slotIndex: slotIdx, enabled: rule.targetValue) else {
                        return .failure(.slotInvalid("Required slot \(rule.key) failed binary slot validation."))
                    }
                } else {
                    _ = setBinarySlotValue(slotIndex: slotIdx, enabled: rule.targetValue)
                }
            }
            objectWillChange.send()
            return .success(())
        }
    }

    func revertSlotRules(_ rules: [MGSlotRule]) {
        guard case .success(let layout) = refreshCacheDataResolution() else { return }
        let savedOrig = NSDictionary(contentsOf: MGURL.savedGestaltURL)
        for rule in rules {
            guard let slotIdx = layout.featureSlotIndices[rule.key] else { continue }
            if let origVal = MGCacheDataCoordinator.shared.originalSlotValue(forKey: rule.key, layout: layout, savedOriginalDict: savedOrig) {
                _ = setBinarySlotValue(slotIndex: slotIdx, enabled: origVal)
            }
        }
        objectWillChange.send()
    }

    func isChinaCacheUnlocked() -> Bool {
        guard case .success(let layout) = refreshCacheDataResolution(),
              let gt = readBinarySlotValue(slotIndex: layout.greenTeaIndex),
              let ngt = readBinarySlotValue(slotIndex: layout.notGreenTeaIndex) else { return false }
        return !gt && ngt
    }

    func setChinaCacheUnlocked(_ unlock: Bool) -> Result<Void, MGCacheResolutionError> {
        switch refreshCacheDataResolution() {
        case .failure(let err):
            return .failure(err)
        case .success(let layout):
            let extra = cacheExtra
            extra.removeObject(forKey: MGCacheDataLayout.greenTeaKey)
            extra.removeObject(forKey: MGCacheDataLayout.notGreenTeaKey)
            extra.removeObject(forKey: "green-tea")
            extra.removeObject(forKey: "not-green-tea")

            if unlock {
                guard setBinarySlotValue(slotIndex: layout.greenTeaIndex, enabled: false),
                      setBinarySlotValue(slotIndex: layout.notGreenTeaIndex, enabled: true) else {
                    return .failure(.slotInvalid("Failed to write green-tea=false / not-green-tea=true into CacheData."))
                }
            } else {
                let savedOrig = NSDictionary(contentsOf: MGURL.savedGestaltURL)
                let baseline = MGCacheDataCoordinator.shared.originalFlags(for: layout, savedOriginalDict: savedOrig)
                let origGT = baseline?.greenTea ?? true
                let origNGT = baseline?.notGreenTea ?? false
                guard setBinarySlotValue(slotIndex: layout.greenTeaIndex, enabled: origGT),
                      setBinarySlotValue(slotIndex: layout.notGreenTeaIndex, enabled: origNGT) else {
                    return .failure(.slotInvalid("Failed to restore original green-tea / not-green-tea values in CacheData."))
                }
            }

            if case .failure(let vErr) = MGCacheDataCoordinator.shared.validateTransition(
                from: NSDictionary(contentsOf: MGURL.preApplyGestaltURL) ?? mgCurrentDict,
                to: mgCurrentDict,
                using: layout
            ) {
                return .failure(vErr)
            }
            objectWillChange.send()
            return .success(())
        }
    }

    func isWapiConvertedToWifi() -> Bool {
        guard case .success(let layout) = refreshCacheDataResolution(),
              let wIdx = layout.wapiIndex,
              let wVal = readBinarySlotValue(slotIndex: wIdx) else { return false }
        return !wVal
    }

    func setWapiConvertedToWifi(_ toWifi: Bool) -> Result<Void, MGCacheResolutionError> {
        switch refreshCacheDataResolution() {
        case .failure(let err):
            return .failure(err)
        case .success(let layout):
            guard let wIdx = layout.wapiIndex else {
                return .failure(.invalidTargetDescriptor("Current system library has no wapi slot descriptor."))
            }
            let extra = cacheExtra
            extra.removeObject(forKey: MGCacheDataLayout.wapiKey)
            extra.removeObject(forKey: "wapi")

            if toWifi {
                guard setBinarySlotValue(slotIndex: wIdx, enabled: false) else {
                    return .failure(.slotInvalid("Failed to write wapi=false into CacheData."))
                }
            } else {
                let savedOrig = NSDictionary(contentsOf: MGURL.savedGestaltURL)
                let baseline = MGCacheDataCoordinator.shared.originalFlags(for: layout, savedOriginalDict: savedOrig)
                let origWapi = baseline?.wapi ?? true
                guard setBinarySlotValue(slotIndex: wIdx, enabled: origWapi) else {
                    return .failure(.slotInvalid("Failed to restore original wapi value in CacheData."))
                }
            }
            objectWillChange.send()
            return .success(())
        }
    }

    func isMediaHealthSlotSupported(_ key: String) -> Bool {
        return isFeatureSlotSupported(key)
    }

    func mediaHealthSlotEnabled(_ key: String) -> Bool {
        return featureSlotState(forKey: key) ?? false
    }

    func setMediaHealthSlot(_ key: String, enabled: Bool) -> Result<Void, MGCacheResolutionError> {
        guard setFeatureSlotState(forKey: key, enabled: enabled) else {
            return .failure(.slotInvalid("Slot \(key) is unavailable or invalid on current system."))
        }
        return .success(())
    }

    func isSpatialAudioEnabled() -> Bool {
        let rec = featureSlotState(forKey: MGCacheDataLayout.spatialAudioRecKey) ?? false
        let ft = featureSlotState(forKey: MGCacheDataLayout.spatialFaceTimeAudioKey) ?? false
        return rec || ft
    }

    func setSpatialAudioEnabled(_ enabled: Bool) -> Result<Void, MGCacheResolutionError> {
        let okFT = setFeatureSlotState(forKey: MGCacheDataLayout.spatialFaceTimeAudioKey, enabled: enabled)
        let okRec: Bool
        if enabled {
            okRec = isSpatialAudioQuadMicSupported() ? setFeatureSlotState(forKey: MGCacheDataLayout.spatialAudioRecKey, enabled: true) : true
        } else {
            okRec = setFeatureSlotState(forKey: MGCacheDataLayout.spatialAudioRecKey, enabled: false)
        }
        if !okFT && !okRec {
            return .failure(.slotInvalid("Spatial audio slots are unavailable or invalid on current system."))
        }
        return .success(())
    }

    func isShutterMuteUnlocked() -> Bool {
        let relax = featureSlotState(forKey: MGCacheDataLayout.shutterRelaxationKey) ?? false
        let kbPreserve = featureSlotState(forKey: MGCacheDataLayout.shutterKeyboardMutePreserveKey) ?? true
        let legPreserve = featureSlotState(forKey: MGCacheDataLayout.shutterLegacyMutePreserveKey) ?? true
        return relax && !kbPreserve && !legPreserve
    }

    func setShutterMuteUnlocked(_ unlock: Bool) -> Result<Void, MGCacheResolutionError> {
        if unlock {
            let rules = [
                MGSlotRule(key: MGCacheDataLayout.shutterRelaxationKey, targetValue: true, required: true),
                MGSlotRule(key: MGCacheDataLayout.shutterKeyboardMutePreserveKey, targetValue: false, required: false),
                MGSlotRule(key: MGCacheDataLayout.shutterLegacyMutePreserveKey, targetValue: false, required: false)
            ]
            return applySlotRules(rules)
        } else {
            let rules = [
                MGSlotRule(key: MGCacheDataLayout.shutterRelaxationKey, targetValue: false, required: false),
                MGSlotRule(key: MGCacheDataLayout.shutterKeyboardMutePreserveKey, targetValue: true, required: false),
                MGSlotRule(key: MGCacheDataLayout.shutterLegacyMutePreserveKey, targetValue: true, required: false)
            ]
            revertSlotRules(rules)
            return .success(())
        }
    }

    func isPhotoTonePipelineEnabled() -> Bool {
        let p1 = featureSlotState(forKey: MGCacheDataLayout.photosLocalLightKey) ?? false
        let p2 = featureSlotState(forKey: MGCacheDataLayout.toneMappingKey) ?? false
        let p3 = featureSlotState(forKey: MGCacheDataLayout.hdrDeferredProcessingKey) ?? false
        return p1 && p2 && p3
    }

    func setPhotoTonePipelineEnabled(_ enabled: Bool) -> Result<Void, MGCacheResolutionError> {
        if enabled {
            return applySlotRules([
                MGSlotRule(key: MGCacheDataLayout.photosLocalLightKey, targetValue: true, required: false),
                MGSlotRule(key: MGCacheDataLayout.toneMappingKey, targetValue: true, required: false),
                MGSlotRule(key: MGCacheDataLayout.hdrDeferredProcessingKey, targetValue: true, required: false)
            ])
        } else {
            revertSlotRules([
                MGSlotRule(key: MGCacheDataLayout.photosLocalLightKey, targetValue: false, required: false),
                MGSlotRule(key: MGCacheDataLayout.toneMappingKey, targetValue: false, required: false),
                MGSlotRule(key: MGCacheDataLayout.hdrDeferredProcessingKey, targetValue: false, required: false)
            ])
            return .success(())
        }
    }

    func isSpatialStereoVideoEnabled() -> Bool {
        let s1 = featureSlotState(forKey: MGCacheDataLayout.spatialOverCaptureKey) ?? false
        let s2 = featureSlotState(forKey: MGCacheDataLayout.stereoAudioRecKey) ?? false
        let s3 = featureSlotState(forKey: MGCacheDataLayout.p3VideoRecKey) ?? false
        return s1 && s2 && s3
    }

    func setSpatialStereoVideoEnabled(_ enabled: Bool) -> Result<Void, MGCacheResolutionError> {
        if enabled {
            return applySlotRules([
                MGSlotRule(key: MGCacheDataLayout.spatialOverCaptureKey, targetValue: true, required: false),
                MGSlotRule(key: MGCacheDataLayout.stereoAudioRecKey, targetValue: true, required: false),
                MGSlotRule(key: MGCacheDataLayout.p3VideoRecKey, targetValue: true, required: false)
            ])
        } else {
            revertSlotRules([
                MGSlotRule(key: MGCacheDataLayout.spatialOverCaptureKey, targetValue: false, required: false),
                MGSlotRule(key: MGCacheDataLayout.stereoAudioRecKey, targetValue: false, required: false),
                MGSlotRule(key: MGCacheDataLayout.p3VideoRecKey, targetValue: false, required: false)
            ])
            return .success(())
        }
    }

    func isCameraControlSuiteEnabled() -> Bool {
        let c1 = featureSlotState(forKey: MGCacheDataLayout.camButtonKey) ?? false
        let c2 = featureSlotState(forKey: MGCacheDataLayout.touchSensitiveCamControlKey) ?? false
        let c3 = featureSlotState(forKey: MGCacheDataLayout.hardwareDetentsKey) ?? false
        let c4 = featureSlotState(forKey: MGCacheDataLayout.cameraHapticsKey) ?? false
        return c1 && c2 && c3 && c4
    }

    func setCameraControlSuiteEnabled(_ enabled: Bool) -> Result<Void, MGCacheResolutionError> {
        if enabled {
            return applySlotRules([
                MGSlotRule(key: MGCacheDataLayout.camButtonKey, targetValue: true, required: false),
                MGSlotRule(key: MGCacheDataLayout.touchSensitiveCamControlKey, targetValue: true, required: false),
                MGSlotRule(key: MGCacheDataLayout.hardwareDetentsKey, targetValue: true, required: false),
                MGSlotRule(key: MGCacheDataLayout.cameraHapticsKey, targetValue: true, required: false)
            ])
        } else {
            revertSlotRules([
                MGSlotRule(key: MGCacheDataLayout.camButtonKey, targetValue: false, required: false),
                MGSlotRule(key: MGCacheDataLayout.touchSensitiveCamControlKey, targetValue: false, required: false),
                MGSlotRule(key: MGCacheDataLayout.hardwareDetentsKey, targetValue: false, required: false),
                MGSlotRule(key: MGCacheDataLayout.cameraHapticsKey, targetValue: false, required: false)
            ])
            return .success(())
        }
    }

    func isLegacyBatteryInfoEnabled() -> Bool {
        let b1 = featureSlotState(forKey: MGCacheDataLayout.legacyBatteryInfoKey) ?? false
        let b2 = featureSlotState(forKey: MGCacheDataLayout.legacyDynamicEndOfChargeKey) ?? false
        return b1 && b2
    }

    func setLegacyBatteryInfoEnabled(_ enabled: Bool) -> Result<Void, MGCacheResolutionError> {
        if enabled {
            return applySlotRules([
                MGSlotRule(key: MGCacheDataLayout.legacyBatteryInfoKey, targetValue: true, required: false),
                MGSlotRule(key: MGCacheDataLayout.legacyDynamicEndOfChargeKey, targetValue: true, required: false)
            ])
        } else {
            revertSlotRules([
                MGSlotRule(key: MGCacheDataLayout.legacyBatteryInfoKey, targetValue: false, required: false),
                MGSlotRule(key: MGCacheDataLayout.legacyDynamicEndOfChargeKey, targetValue: false, required: false)
            ])
            return .success(())
        }
    }

    func isHighLuminanceAODEnabled() -> Bool {
        let a1 = featureSlotState(forKey: MGCacheDataLayout.highLuminanceAODKey) ?? false
        let a2 = featureSlotState(forKey: MGCacheDataLayout.aodFlipbookKey) ?? false
        return a1 && a2
    }

    func setHighLuminanceAODEnabled(_ enabled: Bool) -> Result<Void, MGCacheResolutionError> {
        if enabled {
            return applySlotRules([
                MGSlotRule(key: MGCacheDataLayout.highLuminanceAODKey, targetValue: true, required: false),
                MGSlotRule(key: MGCacheDataLayout.aodFlipbookKey, targetValue: true, required: false)
            ])
        } else {
            revertSlotRules([
                MGSlotRule(key: MGCacheDataLayout.highLuminanceAODKey, targetValue: false, required: false),
                MGSlotRule(key: MGCacheDataLayout.aodFlipbookKey, targetValue: false, required: false)
            ])
            return .success(())
        }
    }

    func isHearingAidSuiteEnabled() -> Bool {
        let h1 = featureSlotState(forKey: MGCacheDataLayout.hearingAidEQKey) ?? false
        let h2 = featureSlotState(forKey: MGCacheDataLayout.hearingAidLEKey) ?? false
        let h3 = featureSlotState(forKey: MGCacheDataLayout.hearingAidPowerRedKey) ?? false
        return h1 && h2 && h3
    }

    func setHearingAidSuiteEnabled(_ enabled: Bool) -> Result<Void, MGCacheResolutionError> {
        if enabled {
            return applySlotRules([
                MGSlotRule(key: MGCacheDataLayout.hearingAidEQKey, targetValue: true, required: false),
                MGSlotRule(key: MGCacheDataLayout.hearingAidLEKey, targetValue: true, required: false),
                MGSlotRule(key: MGCacheDataLayout.hearingAidPowerRedKey, targetValue: true, required: false)
            ])
        } else {
            revertSlotRules([
                MGSlotRule(key: MGCacheDataLayout.hearingAidEQKey, targetValue: false, required: false),
                MGSlotRule(key: MGCacheDataLayout.hearingAidLEKey, targetValue: false, required: false),
                MGSlotRule(key: MGCacheDataLayout.hearingAidPowerRedKey, targetValue: false, required: false)
            ])
            return .success(())
        }
    }

    func isWorkoutUltraSuiteEnabled() -> Bool {
        let w1 = featureSlotState(forKey: MGCacheDataLayout.workoutUltraKey) ?? false
        let w2 = featureSlotState(forKey: MGCacheDataLayout.timeInDaylightKey) ?? false
        return w1 && w2
    }

    func setWorkoutUltraSuiteEnabled(_ enabled: Bool) -> Result<Void, MGCacheResolutionError> {
        if enabled {
            return applySlotRules([
                MGSlotRule(key: MGCacheDataLayout.workoutUltraKey, targetValue: true, required: false),
                MGSlotRule(key: MGCacheDataLayout.timeInDaylightKey, targetValue: true, required: false)
            ])
        } else {
            revertSlotRules([
                MGSlotRule(key: MGCacheDataLayout.workoutUltraKey, targetValue: false, required: false),
                MGSlotRule(key: MGCacheDataLayout.timeInDaylightKey, targetValue: false, required: false)
            ])
            return .success(())
        }
    }

    func isUSBloodOxygenUnlocked() -> Bool {
        if let val = featureSlotState(forKey: MGCacheDataLayout.usBloodOxygenKey) {
            return !val
        }
        return false
    }

    func setUSBloodOxygenUnlocked(_ unlock: Bool) -> Result<Void, MGCacheResolutionError> {
        if unlock {
            return applySlotRules([
                MGSlotRule(key: MGCacheDataLayout.usBloodOxygenKey, targetValue: false, required: false)
            ])
        } else {
            revertSlotRules([
                MGSlotRule(key: MGCacheDataLayout.usBloodOxygenKey, targetValue: true, required: false)
            ])
            return .success(())
        }
    }

    func loadFromPlist(url: URL) {
        if let mutable = Self.loadMutableDict(from: url) {
            mgCurrentDict = mutable
            refreshCacheDataResolution()
        }
    }

    func saveToPlist(url: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: mgCurrentDict, format: .binary, options: 0)
        try data.write(to: url, options: .atomic)
    }

    func mgKeyBinding(_ keys: [String]) -> Binding<Bool> {
        let extra = cacheExtra
        return Binding<Bool>(
            get: {
                for key in keys {
                    if let val = extra[key] as? NSNumber, val.boolValue { return true }
                }
                return false
            },
            set: { newVal in
                for key in keys {
                    extra[key] = newVal ? NSNumber(value: 1) : NSNumber(value: 0)
                }
                self.objectWillChange.send()
            }
        )
    }

    func mgByteBinding(key: String) -> Binding<Bool> {
        let extra = cacheExtra
        return Binding<Bool>(
            get: {
                if let val = extra[key] as? NSNumber { return val.intValue != 0 }
                return false
            },
            set: { newVal in
                extra[key] = NSNumber(value: newVal ? 1 : 0)
                self.objectWillChange.send()
            }
        )
    }

    func mgTrollPadBinding() -> Binding<Bool> {
        return Binding<Bool>(
            get: { mgIsIPadOSLikeMode(self.mgCurrentDict) },
            set: { newVal in
                _ = self.mgSetiPadOS(enable: newVal)
                self.objectWillChange.send()
            }
        )
    }

    func isEnabled(_ keys: [String]) -> Bool {
        let extra = cacheExtra
        for key in keys {
            if let val = extra[key] as? NSNumber, val.boolValue { return true }
        }
        return false
    }

    func mgSetiPadOS(enable: Bool) -> Bool {
        let extra = cacheExtra
        if enable {
            extra["uKc7FPnEO++lVhHWHFlGbQ"] = NSNumber(value: 1)
            extra["mG0AnH/Vy1veoqoLRAIgTA"] = NSNumber(value: 1)
            extra["UCG5MkVahJxG1YULbbd5Bg"] = NSNumber(value: 1)
            extra["ZYqko/XM5zD3XBfN5RmaXA"] = NSNumber(value: 1)
            extra["nVh/gwNpy7Jv1NOk00CMrw"] = NSNumber(value: 1)
            extra["qeaj75wk3HF4DwQ8qbIi7g"] = NSNumber(value: 1)
            extra[MGKey.deviceClassNumber] = NSNumber(value: 3)
            extra[MGKey.deviceClass] = "iPad"
        } else {
            for key in MGKey.ipadosCacheEx {
                extra.removeObject(forKey: key)
            }
            extra[MGKey.deviceClassNumber] = NSNumber(value: 1)
            extra[MGKey.deviceClass] = "iPhone"
        }
        return true
    }
}

private extension NSDictionary {
    @objc convenience init?(mgPlistData data: Data) {
        guard let obj = try? PropertyListSerialization.propertyList(
            from: data,
            options: [.mutableContainersAndLeaves],
            format: nil
        ) as? NSDictionary else {
            return nil
        }
        self.init(dictionary: obj)
    }
}

private extension NSMutableDictionary {
    @objc convenience init?(mgPlistData data: Data) {
        guard let obj = try? PropertyListSerialization.propertyList(
            from: data,
            options: [.mutableContainersAndLeaves],
            format: nil
        ) as? NSMutableDictionary else {
            return nil
        }
        self.init(dictionary: obj)
    }
}
