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
    eyebrow: 'v0.15.0 · 现已支持分应用输入法与 HUD',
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
        { text: '多屏亮度、蓝牙电量、输入法三模式与保持常亮', strong: true },
        { text: '顺手直达；支持全局锁定与分应用自动记忆，卡片顺序也可自由编排。' },
      ],
      tone: 'blue',
    },
    {
      slot: 'input-method',
      kicker: '输入法',
      title: '切应用，自动切好输入法。',
      body: [
        { text: '支持关闭、全局锁定与分应用规则三种互斥模式，按' },
        { text: '固定规则 → 自动记忆 → 共享默认（或保持当前）', strong: true },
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
        { text: '大小核曲线、内存压力、风扇转速与单核进程排行', strong: true },
        { text: '；悬停即可退出或 ⌥ 强制结束异常进程。' },
      ],
      tone: 'indigo',
    },
    {
      slot: 'window-layout',
      kicker: '窗口与布局',
      title: '切得顺手，摆得整齐。',
      body: [
        { text: '固定应用网格支持 1–9 键直达与多窗实时缩略图；拖到' },
        { text: '顶部悬浮布局栏或贴近屏幕边缘', strong: true },
        { text: '，半屏、四角与三等分一松手就落位。' },
      ],
      animatedHint: true,
      tone: 'teal',
    },
    {
      slot: 'gestures',
      kicker: '手势与鼠键',
      title: '轻划一下，直达动作。',
      body: [
        { text: '按住右键画出 8 方向轨迹或滚轮手势，原生菜单毫发无损；外接鼠标独立反转与' },
        { text: '像素级平滑滚动', strong: true },
        { text: '，完全不影响触控板。' },
      ],
      animatedHint: true,
      tone: 'blue',
    },
    {
      slot: 'capture',
      kicker: '截图与贴图',
      title: '框选、标注、钉在桌面。',
      body: [
        { text: '双排标注与圆角微调一气呵成，内置' },
        { text: '6400 万像素滚动长截图、桌面悬浮贴图与本地 Vision OCR', strong: true },
        { text: '，图文与二维码离线即识。' },
      ],
      animatedHint: true,
      tone: 'violet',
    },
    {
      slot: 'battery-ble',
      kicker: '电池与解锁',
      title: '靠近解锁，离开锁屏。',
      body: [
        { text: '同时绑定 iPhone 与 Apple Watch，支持 Wi-Fi 安全区与钥匙串极速解锁；在 macOS 26.4+ 原生设定' },
        { text: '80% 充电上限、航行模式与 4 步自动校准', strong: true },
        { text: '。' },
      ],
      tone: 'teal',
    },
  ],
  gallery: {
    title: '细节，藏在每一次顺手里。',
    sub: '没有复杂教程，装上就会用。',
    items: [
      {
        slot: 'menubar',
        caption: '菜单栏自由编排，支持切换为 80⚡ 紧凑内嵌电量',
        tone: 'blue',
      },
      {
        slot: 'settings',
        caption: '统一设置中心，原生浅深双外观与全局快捷键冲突检测',
        tone: 'indigo',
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
        a: 'Tack 严格按功能按需申请权限，未开启的模块绝不弹窗：仅使用「输入法切换与 HUD」无需任何权限；「全局手势 / 鼠键 / 窗口 / 蓝牙输入解锁」需要辅助功能；「屏幕截图与窗口缩略图」需要屏幕录制（剪贴板贴图不需要）；「罗技 HID++ 模式切换键」需要输入监控；「电池自动放电与校准」需在登录项中以触控 ID 批准后台助手。',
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
