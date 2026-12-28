import type { SiteCopy } from './types';

export const zhCopy: SiteCopy = {
  lang: 'zh',
  meta: {
    title: 'Tack — 一枚图钉，钉住你的 Mac 日常',
    description:
      '开源、免费、纯原生的 macOS 菜单栏效率工具。把控制中心、系统监控、分应用输入法与 HUD、窗口切换与布局、右键手势、截图贴图与 OCR、电池限充与蓝牙解锁收进一枚图标，仅 8.2 MB。',
  },
  nav: {
    features: '功能',
    more: '原生',
    install: '安装',
    faq: '常见问题',
    download: '下载',
    altLangLabel: 'English',
  },
  hero: {
    eyebrow: 'v0.18.0 · 零拷贝 OCR、系统翻译会话池与 O(1) 历史记录',
    title: 'Tack',
    lede: [
      { text: '把十二项高频桌面工具，收进菜单栏的一枚图钉。' },
      { text: '没有冗余图标，没有 Electron 臃肿', strong: true },
      { text: '，只有原生 Mac 的轻盈。' },
    ],
    primaryCta: '免费下载',
    ghostCta: '在 GitHub 查看 ›',
    metaSuffix: 'Apple Silicon · 需 macOS 14+ · Apple 公证',
    beforeLabel: '整理前',
    afterLabel: 'Tack',
    replayLabel: '再看一遍',
  },
  featuresHeader: {
    title: '简洁，是最好的效率。',
    sub: [
      { text: '从屏幕亮度到窗口布局，从右键手势到长图 OCR，' },
      { text: '需要时出现，用完即隐。', strong: true },
    ],
  },
  featureRows: [
    {
      slot: 'control-center',
      kicker: '控制中心',
      title: '常用开关，一点就到。',
      body: [
        { text: '左键点击图钉展开毛玻璃浮窗，' },
        { text: '多屏亮度音量、蓝牙电量、输入法三模式、保持常亮与屏幕清洁/锁键盘', strong: true },
        { text: '顺手直达；支持全局快捷键呼出，卡片顺序与显隐也可自由编排。' },
      ],
      fit: 'popover',
      tone: 'blue',
    },
    {
      slot: 'input-method',
      kicker: '输入法',
      title: '切应用，自动切好输入法。',
      body: [
        { text: '支持关闭、全局锁定与分应用规则三种互斥模式，按' },
        { text: '固定规则 → 自动记忆 → 共享默认（或不切换）', strong: true },
        { text: '智能切换，应用内手动切换绝不拉回；并附带不抢焦点的图标 + 简称轻提示 HUD。' },
      ],
      tone: 'violet',
    },
    {
      slot: 'system-monitor',
      kicker: '系统监控',
      title: '性能冷暖，右键即见。',
      body: [
        { text: '右键切换监控面板，一眼看清' },
        { text: '大小核曲线、内存压力（App/联动/压缩）、风扇转速与单核进程排行', strong: true },
        { text: '；悬停即可退出或 ⌥ 强制结束异常进程。' },
      ],
      fit: 'popover',
      tone: 'indigo',
    },
    {
      slot: 'display',
      kicker: '显示器',
      title: '多屏调度，一台不落。',
      body: [
        { text: '可视化排列并读取真实壁纸，支持主屏切换、一键断开与' },
        { text: '外接屏接入自动断开内建屏、场景预设与 DDC/CI 亮度音量', strong: true },
        { text: '；支持亮度键路由、HiDPI/刷新率切换与快捷键一键关键盘背光。' },
      ],
      tone: 'teal',
    },
    {
      slot: 'window-layout',
      kicker: '窗口与布局',
      title: '切得顺手，摆得整齐。',
      body: [
        { text: '固定应用网格（1–9 键直达、多窗缩略图、同步未读角标）与紧凑横向 MRU 切换条；' },
        { text: '顶部布局栏、贴边分屏、分屏留白、跨屏移动、摇动聚焦与程序坞预览', strong: true },
        { text: '一应俱全，支持独立快捷键与布局恢复。' },
      ],
      animatedHint: true,
      tone: 'blue',
    },
    {
      slot: 'gestures',
      kicker: '右键手势',
      title: '轻划一下，直达动作。',
      body: [
        { text: '按住右键画出 8 方向轨迹或滚轮手势，原生菜单毫发无损；支持' },
        { text: '分应用规则、悬停超时取消、自定义轨迹颜色线宽', strong: true },
        { text: '，并可绕过按住 ⌘Q 退出确认或执行命令/网址。' },
      ],
      animatedHint: true,
      tone: 'indigo',
    },
    {
      slot: 'keyboard-mouse',
      kicker: '键盘与鼠标',
      title: '分设备改键，手感拉满。',
      body: [
        { text: '零权限分键盘改键（内置 HHKB / Caps / Win-Mac 预设）与' },
        { text: 'HoldCombo 长按组合连发、分设备鼠标滚轮调速（0.5×–3.0×）与像素级平滑滚动', strong: true },
        { text: '；支持中键/侧键/扩展键与罗技 HID++ 2.0 多键接管。' },
      ],
      tone: 'teal',
    },
    {
      slot: 'capture',
      kicker: '截图与贴图',
      title: '框选、标注、钉在桌面。',
      body: [
        { text: '双排标注与圆角微调，内置' },
        { text: '6400 万像素滚动长截图、可穿透/恢复贴图、三模式拖放架与本地 Vision OCR/二维码', strong: true },
        { text: '（支持直接识别剪贴板）。' },
      ],
      animatedHint: true,
      tone: 'violet',
    },
    {
      slot: 'battery-ble',
      kicker: '电池与蓝牙解锁',
      title: '靠近解锁，离开锁屏。',
      body: [
        { text: '查看 AirPods 左右耳与充电盒电量、切换音频输出与低电量提醒；多信标与 Wi-Fi 安全区智能锁屏解锁；在 macOS 26.4+ 原生设定' },
        { text: '80%–100% 充电上限、航行模式、MagSafe 灯控与 4 步自动校准', strong: true },
        { text: '。' },
      ],
      tone: 'blue',
    },
  ],
  gallery: {
    title: '细节，藏在每一次顺手里。',
    sub: '没有复杂教程，装上就会用。',
    items: [
      {
        slot: 'menubar',
        caption: '菜单栏自由编排：11 项指标、1s/2s/5s 刷新、紧凑双行、隐藏图标与快捷键呼出',
        tone: 'blue',
      },
      {
        slot: 'settings',
        caption: '12 大原生设置页：浅深双外观、全局快捷键冲突检测与全量 JSON 导入导出',
        tone: 'indigo',
      },
    ],
  },
  allFeatures: {
    title: '全部十二项功能一览',
    sub: '对照应用内 12 个设置模块，每一项都基于原生系统能力直编实现。',
    groups: [
      {
        title: '输入法',
        items: [
          '关闭 / 全局锁定 / 分应用规则三种互斥模式',
          '优先级：固定规则 → 自动记忆 → 共享默认（或不切换）',
          '无焦点图标 + 简称 HUD，可选触发时机与位置',
          'Carbon TIS 零侵入调用，不修改系统偏好文件',
        ],
      },
      {
        title: '键盘',
        items: [
          '零权限 IOHIDUserDevice 分设备物理键盘改键',
          '4 套预设：HHKB 退格互换、Caps→Ctrl、Caps→Esc、Win↔Mac',
          'HoldCombo 长按组合键（支持连发与 100–500ms 防误触）',
          '支持排除指定应用，仅在需要时生效',
        ],
      },
      {
        title: '右键手势',
        items: [
          '1–4 段 8 方向轨迹与按住右键滚轮（⇅↑ / ⇅↓）',
          '原生右键菜单零干扰，支持悬停超时自动取消',
          '分应用覆盖规则、黑名单与自定义轨迹颜色线宽',
          '触发快捷键、打开应用/URL/命令与 35+ 原生系统动作',
        ],
      },
      {
        title: '鼠标与滚轮',
        items: [
          '分设备独立配置滚轮反转、0.5×–3.0× 调速与平滑滚动',
          '完全不影响触控板自然滚动方向与手势',
          '自定义中键、前后侧键及标准扩展键（button 5–31）',
          '罗技 HID++ 2.0 接管（模式切换 / 拇指手势 / DPI / Easy-Switch）',
        ],
      },
      {
        title: '窗口切换',
        items: [
          '固定网格面板（1–9 键直达、拖拽排序、未运行点击启动）',
          '紧凑横向 MRU 切换条（按住 Tab/⇧Tab 切、松开即切）',
          '悬停多窗口实时缩略图预览与单窗口快速关闭',
          '同步 Dock 未读消息角标，支持运行中应用排序',
          '支持按鼠标所在显示器与当前桌面空间过滤，跨屏多窗口显示 1/2 角标与预览',
        ],
      },
      {
        title: '窗口布局',
        items: [
          '顶部悬浮布局栏与屏幕边缘吸附（半屏/四角/三等分/居中）',
          '分屏留白、跨显示器移动、独立全局快捷键与位置恢复',
          '摇动标题栏聚焦当前应用，再摇恢复',
          '程序坞悬停窗口预览、再点图标最小化与调度中心增强',
        ],
      },
      {
        title: '截图与贴图',
        items: [
          '双排标注、圆角微调与可自定义的左/右键鼠标输出动作',
          '6400 万像素自动/手动滚动长截图',
          '悬浮贴图（缩放、透明度、旋转翻转、穿透与可选退出恢复）',
          '三模式拖放架、本地 Vision OCR 与二维码（含剪贴板直接识别）',
        ],
      },
      {
        title: '蓝牙',
        items: [
          '设备电量监控（含 AirPods 左/右耳与充电盒）、隐藏不常用设备',
          '一键连接/断开、音频输出切换、连接动画 HUD 与低电量提醒',
          '多信标（iPhone + Watch）靠近解锁与三种离开锁屏策略',
          'Wi-Fi 安全区暂停锁屏、靠近仅唤醒不解锁与钥匙串密码输入',
        ],
      },
      {
        title: '显示器',
        items: [
          '多屏可视化排列（读取真实壁纸）、主屏切换与一键断开/恢复',
          '外接屏接入自动断开内建屏、多套场景预设保存与切换',
          'DDC/CI 硬件亮度音量、软件调光回退与外接屏亮度跟随',
          '亮度键路由（跟随鼠标/全部/仅内建）、HiDPI/刷新率与快捷键关键盘背光',
        ],
      },
      {
        title: '电池',
        items: [
          'macOS 26.4+ PowerUI 原生 80%–100% 充电上限与临时充满',
          '航行模式、自动放电与原生 SMAppService 后台助手（支持触控 ID）',
          '4 步自动电池校准（联动防休眠）与 14/30/60 天定时提醒',
          'MagSafe 指示灯状态联动或常亮/熄灭控制',
        ],
      },
      {
        title: '菜单栏',
        items: [
          '自由组合 11 项常驻指标（图标/电池/电量/网速/CPU/内存/GPU/磁盘/温度/风扇）',
          '支持紧凑双行模式、1s/2s/5s 刷新间隔、实时拖拽排序与放大预览',
          '支持完全隐藏菜单栏图标，并通过全局快捷键呼出控制中心',
          '控制中心卡片显隐与排序编排，双面板（控制中心/系统监控）自由切换',
        ],
      },
      {
        title: '通用与系统工具',
        items: [
          '屏幕清洁纯黑全屏遮罩（屏蔽全部键鼠输入，长按 Esc 退出）',
          '锁定键盘防擦拭/宠物误触（保留鼠标点击顶部浮条解锁）',
          '保持常亮（Keep Awake）定时（1h/2h/4h/不限时）与模式选择',
          '全局快捷键总览与冲突检测、全量 JSON 导入导出与签名自动更新',
        ],
      },
    ],
  },
  more: {
    title: '轻到像系统的一部分。',
    sub: [
      { text: '基于 Go 与 Swift 原生直编，' },
      { text: '无 WebView，无 cgo，无遥测', strong: true },
      { text: '，所有配置原子写入本地。' },
    ],
    tiles: [
      {
        icon: 'bolt',
        title: '原生轻量',
        desc: '整个 arm64 安装包仅数兆大小，常驻轻量、不拖慢系统响应。',
      },
      {
        icon: 'shield',
        title: '按需申请权限',
        desc: '不启用对应功能绝不弹窗索要权限；解锁凭据仅加密存放在系统钥匙串。',
      },
      {
        icon: 'check',
        title: 'Apple 公证自动更新',
        desc: '通过 Developer ID 签名与 Apple 公证，内置 GitHub Releases 签名校验更新。',
      },
    ],
    chips: [
      '分应用输入法自动记忆',
      '输入法切换轻提示 HUD',
      '罗技 HID++ 2.0 接管',
      '分键盘 HoldCombo',
      '桌面拖放架',
      '屏幕清洁遮罩',
      '锁定键盘防误触',
      '保持常亮定时',
      '摇动聚焦',
      '程序坞窗口预览',
      '调度中心增强',
      'MagSafe 指示灯控制',
      '台式 Mac 智能适配',
    ],
    note: '支持 macOS 14.0（Sonoma）及以上 · Apple Silicon 原生，Intel 可通过源码自行编译。',
  },
  install: {
    title: '一分钟装好。',
    sub: '已签名并通过 Apple 公证，拖入应用程序即可直接运行。',
    steps: [
      {
        num: '1',
        title: '下载镜像',
        desc: '点击下方按钮获取最新版本的 tack-arm64.dmg。',
      },
      {
        num: '2',
        title: '拖入应用程序',
        desc: '打开 .dmg 后将 Tack 拖进 Applications 文件夹。',
      },
      {
        num: '3',
        title: '点亮图钉',
        desc: '运行 Tack，按需要开启控制中心、手势或蓝牙解锁。',
      },
    ],
    sourceLabel: 'Intel Mac / 源码构建',
    sourceCmd: 'git clone https://github.com/sgaxun/tack.git && cd tack && go tool mygo build -platform darwin/amd64',
    copyBtn: '复制',
    copiedBtn: '已复制',
  },
  faq: {
    title: '常见问题',
    items: [
      {
        q: '为什么需要辅助功能、屏幕录制等系统权限？不给能用吗？',
        a: 'Tack 严格按功能按需申请权限，未开启的模块绝不弹窗：仅使用「输入法切换与 HUD」或「分设备键盘改键」无需任何权限；「全局手势 / 鼠键 / 窗口 / 蓝牙输入解锁」需要辅助功能；「屏幕截图与窗口缩略图」需要屏幕录制（剪贴板贴图与剪贴板 OCR/二维码不需要）；「罗技 HID++ 监听」需要输入监控；「蓝牙靠近解锁与电量」需要蓝牙，Wi-Fi 安全区读取 SSID 需要定位服务；「电池自动放电与校准」需在登录项中以触控 ID 批准后台助手。',
      },
      {
        q: '支持哪些 macOS 版本和机型？',
        a: '需要 macOS 14.0（Sonoma）及以上，官方 Release 提供 Apple Silicon（arm64）签名公证版。Intel 机型可安装 Go 1.27+ 后在本地运行 go tool mygo build -platform darwin/amd64 编译。',
      },
      {
        q: '电池 80% 充电上限在所有 Mac 上都能用吗？',
        a: '原生 PowerUI 充电上限（80% / 85% / 90% / 95%）需在 macOS 26.4+ / 27+ 笔记本机型上使用；对于 Mac mini / Mac Studio 等台式机型，Tack 会自动隐藏菜单栏与控制中心里的电池相关项。',
      },
      {
        q: '输入法锁定与分应用切换会修改系统偏好文件吗？卸载会留残留吗？',
        a: '不会。Tack 通过 purego 直接调用系统 Carbon TIS API（支持关闭 / 全局锁定 / 分应用规则、自动记忆与图标+简称 HUD 轻提示），不修改 com.apple.HIToolbox 系统偏好；退出或卸载后系统即刻恢复原样，仅在 ~/Library/Application Support/Tack/ 保存一份本地 JSON 配置。',
      },
      {
        q: '之后还会新增哪些功能？',
        a: '根据公开 Roadmap，后续计划加入：鼠标按键分应用规则，以及低内存原生剪贴板历史（支持一键转贴图 / OCR）。',
      },
    ],
  },
  footer: {
    left: 'MIT License © 2026 Gong Xun Hu · 原生 Go + Swift 构建',
    links: {
      github: 'GitHub',
      releases: '下载发布版',
      roadmap: '路线图',
      readme: '完整文档',
    },
  },
};
