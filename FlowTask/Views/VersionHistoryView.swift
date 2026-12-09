import SwiftUI

// MARK: - 版本详情

/// 版本详情页只讲一件事：**当前版本相对上一版本改了什么**。
/// 不铺历史版本列表，避免变成一份越写越长、还要维护的「功能总览」。
///
/// 维护方式：每次发版把 `VersionRecord.all` 里那一条换成新的版本号、上一版本号和条目，
/// 页面其他地方不用动；「当前版本」标签直接读 Info.plist，版本号对不上时
/// 会退回到最新一条记录，不会出现空白页。
struct VersionHistoryView: View {
    private var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    private var record: VersionRecord {
        if let exact = VersionRecord.all.first(where: { $0.version == currentVersion }) {
            return exact
        }
        return VersionRecord.all[0]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                ForEach(record.groups, id: \.kind) { group in
                    changeCard(group)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 28)
        }
        .appPageBackground()
        .navigationTitle("版本")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: 顶部

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                Text("v\(record.version)")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)

                Text("当前版本")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(uiColor: .systemBackground))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.accentColor, in: Capsule())

                Spacer(minLength: 0)
            }

            HStack(spacing: 6) {
                Text(record.date)
                    .monospacedDigit()
                if let previous = record.previous {
                    Text("·")
                    Text("相对 v\(previous) 的更新")
                }
            }
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 变更分组

    private func changeCard(_ group: VersionRecord.Group) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: group.kind.icon)
                    .font(.system(size: 13, weight: .semibold))
                Text(group.kind.title)
                    .font(.system(size: 14, weight: .semibold))
            }
            .foregroundStyle(group.kind.tint)

            VStack(alignment: .leading, spacing: 9) {
                ForEach(group.items) { item in
                    HStack(alignment: .top, spacing: 9) {
                        Circle()
                            .fill(group.kind.tint.opacity(0.85))
                            .frame(width: 5, height: 5)
                            .padding(.top, 7)
                        Text(item.text)
                            .font(.system(size: 15))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }
}

// MARK: - 数据

struct VersionRecord: Identifiable {
    enum Kind: String, CaseIterable {
        case added
        case improved
        case fixed

        var title: String {
            switch self {
            case .added: return "新增功能"
            case .improved: return "优化调整"
            case .fixed: return "问题修复"
            }
        }

        var icon: String {
            switch self {
            case .added: return "plus.circle.fill"
            case .improved: return "arrow.triangle.2.circlepath"
            case .fixed: return "wrench.and.screwdriver.fill"
            }
        }

        var tint: Color {
            switch self {
            case .added: return .green
            case .improved: return .blue
            case .fixed: return .orange
            }
        }
    }

    struct Change: Identifiable {
        let kind: Kind
        let text: String
        var id: String { "\(kind.rawValue)-\(text)" }
    }

    struct Group {
        let kind: Kind
        let items: [Change]
    }

    let version: String
    /// 上一个版本号：页面上写成「相对 v1.20 的更新」。
    let previous: String?
    let date: String
    let changes: [Change]

    var id: String { version }

    /// 按「新增 → 优化 → 修复」分组，空组不显示。
    var groups: [Group] {
        Kind.allCases.compactMap { kind in
            let items = changes.filter { $0.kind == kind }
            return items.isEmpty ? nil : Group(kind: kind, items: items)
        }
    }
}

extension VersionRecord {
    /// 只放当前版本这一条：内容写「相对上一版」的增量，不累计旧版本。
    /// 发新版本时整条替换成新的即可。
    static let all: [VersionRecord] = [
        VersionRecord(
            version: "1.81",
            previous: "1.80",
            date: "2026-12-09",
            changes: [
                .init(kind: .added, text: "日历设置里新增「经期日遇上今天」：这一天既是经期日、又是今天时，「今天」那个环默认换成深粉色 —— 和经期粉同一个色系但明显更深，「粉盘 = 经期、深粉环 = 今天」一眼就能分开（以前是白色，浅粉盘上几乎看不出环）。不想用深粉可以在白色 / 深粉色 / 浅灰色里换，也可以把这个开关关掉，继续跟随上面那六套今日环配色"),
                .init(kind: .added, text: "任务页左上角的清单菜单里新增一节「提醒事项清单」：直接列出 iOS 提醒事项里的全部清单（共享清单也在其中），点进去只看这个清单里的任务。以前共享清单里别人建的任务、在提醒事项里改过归属的任务，只能混在智能清单里找。这一页是只读视图，点开不会把任务搬走；正在看某个系统清单时点右下角加号，新任务默认就写回那个清单"),
                .init(kind: .improved, text: "经期跟踪页的今日环改成和日历同一个颜色：以前这一页自己一套（普通日子用文字主色、经期日白色），和日历里那个环对不上。现在两页共用「今日环配色」，在设置里换一套，日历、吸顶周条、经期页的月历一起变"),
                .init(kind: .improved, text: "经期跟踪页里「今天」那个日期数字也换成今日色（原来固定是经期粉）：环已经是紫色 / 蓝色了，数字再单独一个粉，一格里又是两个色系"),
                .init(kind: .improved, text: "提醒事项 / 系统日历 / 健康经期的双向同步逻辑这一版没有改动；共享清单里 A 建的紧急任务，B 端到点弹全屏闹钟这条链路仍然在每轮拉取后对账")
            ]
        ),
        VersionRecord(
            version: "1.80",
            previous: "1.79",
            date: "2026-12-09",
            changes: [
                .init(kind: .fixed, text: "修「在日历界面删除任务会闪退」：SwiftData 删掉一条任务之后，到界面真正刷新之间还有几毫秒，这期间视图还会算一次布局，只要碰到那条已被删除的任务就会直接崩（诊断里只有一行「信号 5」）。现在所有删除都先在内部登记一下，各处遍历任务时先把这些跳过、绝不读它们的属性；任务行自己也加了同样的判断，正在播退场动画的行也不会再去读它"),
                .init(kind: .improved, text: "日历页删除动画不再和数据库抢同一帧：以前删完还会再开一个动画事务，正好撞上「已经删了、界面还没刷新」的那个窗口，这也是那次闪退的来源之一"),
                .init(kind: .fixed, text: "浅色外观下「今天」那一格遇到经期日，环是黑色的，压在玫红实心圆上很脏 —— 现在改成白色，和圆里的白日期是一套；经期跟踪页里同一个位置也一起改成白色"),
                .init(kind: .fixed, text: "浅色外观下日历里「今天」的环和右下角新建任务按钮是两个紫色：环用淡一档的 #B08CFF、按钮用深一档的 #9468F5。现在环统一取按钮那一档，屏幕上只剩一个紫色"),
                .init(kind: .improved, text: "提醒事项 / 系统日历 / 健康经期的双向同步逻辑这一版没有改动语义；共享清单里 A 建的紧急任务，B 端到点弹全屏闹钟这条链路仍然在每轮拉取后对账")
            ]
        ),
        VersionRecord(
            version: "1.79",
            previous: "1.78",
            date: "2026-12-08",
            changes: [
                .init(kind: .fixed, text: "修闪退（诊断里那条「信号 5」）：从系统提醒事项 / 日历拉回数据时，会先按「系统里已经没有这条了」删掉几条本地任务，但后面的去重判断还在读那几条**已经被删掉**的对象——SwiftData 对已删除的模型取属性会直接 trap，表现就是无声无息地闪退。现在删完会重新取一份还活着的再往下走"),
                .init(kind: .improved, text: "同步不再「慢半拍」：自己刚写完系统数据时，会有一小段时间不马上拉取（避免把自己的写入当成别人的改动）。以前每来一条通知就把待办的拉取往后推一次，你在页面上连着点几下，外部改动就一直等不到。现在补拉只认最早的那个时刻，不会被新的往后挤；静默窗口也从 2.5 秒收到 1.5 秒"),
                .init(kind: .improved, text: "推送合并：一次操作（勾完成、改期、改数量）以前会连着发好几条「数据变了」，每条都单独跑一轮推送到系统提醒事项（每次都带一次同步写盘），主线程被反复占住。现在合并成一次"),
                .init(kind: .improved, text: "任务行的截止时间那一行只算一次：文案、颜色、是否过期以前各调各的日历判断，同一行每帧要跑四五次。现在共用同一份年月日，长列表滑动更稳"),
                .init(kind: .improved, text: "日历页「当天的任务」换成区间比较（`start <= 截止 < 次日`），不再逐条做「是不是同一天」的日历运算；一屏几十行、每次重绘都省一遍"),
                .init(kind: .added, text: "日历界面删除任务有动画了：行往左收走、下面的行补上来，0.26 秒之后才真正落库（先播动画再动数据库，动画那一帧不会被同步写盘吞掉）"),
                .init(kind: .added, text: "运行诊断更细：启动的每一步、页签切换、任务完成 / 删除、同步与通知重排都会立刻落盘；另外新增「慢 XXms：……」的记录，主线程上任何一步超过 80 毫秒都会被点名，下一次卡顿不用再猜"),
                .init(kind: .improved, text: "健康经期、提醒事项、系统日历的双向同步逻辑这一版没有改动语义，只减小了阻塞时间；共享清单里 A 建的紧急任务，B 端到达提醒时间弹全屏闹钟这条链路（拉取 → 识别 [紧急] → 本机排闹钟）也照旧在每轮拉取后对账")
            ]
        ),
        VersionRecord(
            version: "1.78",
            previous: "1.77",
            date: "2026-12-08",
            changes: [
                .init(kind: .improved, text: "任务列表不再「越滑越涩」：以前每一行的位置在滚动时都会往列表根部上报一次，根部收到就整张表重算、每行再重新量位置，滚起来一顿一顿。现在位置只记在一个不参与界面刷新的地方，滚动和长列表都顺了"),
                .init(kind: .improved, text: "任务列表的分组与排序从「每次重绘跑七八遍」减到一遍：判空、取行、数条数以前各算各的全量排序，勾一条任务等于把整页重排好几轮。现在一帧只分一次组，勾选、切清单的跟手感明显不同"),
                .init(kind: .improved, text: "排序本身也快了：比较两条任务时以前每次都做一次日历运算（「是不是同一天」），几百条任务就是几千次。现在先把截止日归一化再比时间戳，同样的顺序，代价低一个量级"),
                .init(kind: .improved, text: "日历页：当天的任务、纪念日倒计时以前在页面里被算三四遍，现在只取一次快照；倒计时文案也不再为每一行重新算一遍「下次是哪天」"),
                .init(kind: .improved, text: "农历纪念日的换算加了缓存：一个农历生日落在今年哪天，答案本来就是固定的，以前每显示一处都要从当天起逐日扫最多 400 天。翻周、进纪念日页不再因此卡一下"),
                .init(kind: .improved, text: "周视图翻周的标题不再每一帧新建一个日期格式器；纪念日那一格的数据也只算一次（它以前被引用三处、算三遍）"),
                .init(kind: .improved, text: "清单颜色、标签颜色的解析去掉了 `Scanner`：列表每一行每帧都要解析好几次十六进制串，现在直接按字符取值，同样的颜色、少一层对象开销"),
                .init(kind: .improved, text: "清单菜单里的数量只做筛选不再排序：打开左上角菜单时不用为十来个清单各排一次序")
            ]
        ),
        VersionRecord(
            version: "1.77",
            previous: "1.76",
            date: "2026-12-08",
            changes: [
                .init(kind: .fixed, text: "接着修 Days Matter 备份导入：上一版只做了「解 ZIP」，但它的条目其实是加密的（WinZip AES，标记 99），所以报的还是同一句「认不出格式」。现在补上了解密：PBKDF2 派生密钥 + AES-CTR + HMAC 校验，会先用一组内置口令逐个试，试不出来再问你要口令"),
                .init(kind: .improved, text: "加密备份读不动时不再笼统报错：会明确说「这个备份是加密的」，并给一个口令输入框，输对了当场读出来"),
                .init(kind: .improved, text: "「原版配色」四套图标重做：换成最开始那版「蓝色底 + 白色对勾」的画法，只把底色改成低饱和的粉 / 紫 / 蓝 / 青。之前那四套是拿樱粉心形改色相做的，和你要的不是同一个图标"),
                .init(kind: .fixed, text: "修 App 图标点不动：以前点了色块界面没有任何变化（要等系统那条提示走完才更新），看着就像坏了。现在先立刻选中、再异步换图标，失败会说明原因；万一系统不回调，5 秒后自动恢复可点状态"),
                .init(kind: .fixed, text: "修图标选中框被拉成竖长条：描边和图片现在放在同一个正方形盒子里，不会再错位"),
                .init(kind: .fixed, text: "日历页「RW 纪念日」的颜色统一了：以前 RW 标跟着外层走、只有文字是橙的，两个颜色拼在一起；现在标和字一起着色"),
                .init(kind: .improved, text: "日历设置里调「纪念日 / 当天任务」的上下顺序时，两行会顺着滑过去，不再是瞬间对调"),
                .init(kind: .fixed, text: "修纪念日页左上角导入按钮的图标偏在圆心下方：给图标一个正方形框，玻璃底就跟着正方形画，圆心对齐了"),
                .init(kind: .improved, text: "新建纪念日照着参考重做：顶上「纪念日 · 生日 · 倒计时日」三段切换（高亮块会滑过去），日期拆成「年 / 月 / 日」三颗胶囊，点开是公历月历或农历三列滚轮，重复改成「不重复 / 每年」分段")
            ]
        ),
        VersionRecord(
            version: "1.76",
            previous: "1.75",
            date: "2026-12-08",
            changes: [
                .init(kind: .fixed, text: "修「Days Matter 备份还是导不进来」：那串 50 4B 03 04 是 ZIP 的文件头，备份其实是个压缩包。现在先解包再读里面的 .dmbak，不需要你去解压或转格式"),
                .init(kind: .fixed, text: "修「App 图标页当前图标一片空白」：默认那套（樱粉）的预览图名字拼错，指向一个不存在的资源，所以大图和第一个色块一直是空的；点它也没反应，看着就像切换坏了"),
                .init(kind: .added, text: "新增四套原版图标：最早那版「白心 + 对勾」的插画，只把底色换成低饱和的粉 / 紫 / 蓝 / 青，在「App 图标 → 原版配色」里"),
                .init(kind: .improved, text: "日历页：纪念日模块标题改成「RW 纪念日」，RW 标放大到和标题同一视觉重量；纪念日日期补上年份（2026年1月24日）；任务模块标题不再重复星期（以前是「12月8日 星期二 周二」）"),
                .init(kind: .added, text: "日历设置里新增「显示哪些模块」和「上下顺序」：纪念日与当天任务可以换位置，也可以单独关掉"),
                .init(kind: .added, text: "纪念日新增「生日」类型，单独成栏；三个板块（生日 / 纪念日 / 倒计时日）可以在右上角设置里调顺序，也可以长按板块标题直接上下挪"),
                .init(kind: .improved, text: "任务页改成单页切换：一进来就是当前清单，标题就是清单名，左上角按钮弹出全部清单（带图标和数量），不再先进侧边栏再点一层"),
                .init(kind: .improved, text: "新建任务的圆钮换成和「今日环」同一套配色，换配色时两处一起变，不再是系统蓝")
            ]
        ),
        VersionRecord(
            version: "1.75",
            previous: "1.74",
            date: "2026-12-08",
            changes: [
                .init(kind: .fixed, text: "修「Days Matter 的 .dmbaks 备份在文件选择器里点不动」：那个文件其实是个「包」——带目录结构和图标缩略图的整体，系统默认不肯把包当成单个文件选中，点上去连报错都没有"),
                .init(kind: .fixed, text: "文件选择器换成自己包的版本，按「导入」语义接收，选什么都行：普通文件、目录、包都能点，选中后整个拷进来，再由 App 自己进去找数据"),
                .init(kind: .added, text: "新增一条一定走得通的路：在「文件」里把备份拷贝到「我的 iPhone → FlowTask」，回到导入页点「扫描 App 文件夹」直接读。完全不经过系统选择器"),
                .init(kind: .improved, text: "备份文件名里的 .dmbak / .dmbaks 也认了（之前只按 idmbak 系列猜），包里找数据时这两种排最前"),
                .init(kind: .improved, text: "说明文案改成 .dmbak / .dmbaks，并写清「选不动就走 App 文件夹那条」")
            ]
        ),
        VersionRecord(
            version: "1.74",
            previous: "1.73",
            date: "2026-12-08",
            changes: [
                .init(kind: .fixed, text: "修「取消完成后凭空多出一条同名同时间任务」：以前勾完成会顺手生成下一次，取消时却不收回；现在取消会把它一起撤掉，提醒事项里那条也一并删掉"),
                .init(kind: .fixed, text: "修重复任务在提醒事项里被拆成两条：App 自己管每一次重复，推给提醒事项的那条不再带重复规则 —— 否则在提醒事项里勾完成，iOS 会自动建出「下一次」，回到 App 就变成一条幽灵任务"),
                .init(kind: .fixed, text: "修「在提醒事项里删掉那条，App 里还挂着显示已完成」：已完成的任务现在也会跟着系统侧的删除一起消失"),
                .init(kind: .fixed, text: "修「同样每天重复，有的任务显示循环、有的不显示」：从提醒事项同步进来的任务现在会把重复规则读进本地，两边显示一致"),
                .init(kind: .added, text: "周视图里重复任务带循环符号，一眼分得出「每天 9:00」和「就今天 9:00」"),
                .init(kind: .improved, text: "周视图勾选提速：完成态的沉底排序改到格子内部做，不再让整周的分组缓存和所有分页跟着重建；分组指纹只算「哪天有哪些任务」，勾一下不再重算标题、配色这些用不上的东西")
            ]
        ),
        VersionRecord(
            version: "1.73",
            previous: "1.72",
            date: "2026-12-08",
            changes: [
                .init(kind: .fixed, text: "修「导入日子」里点不动：以前只有末尾那颗小胶囊是按钮，点在标题或说明上一律没反应，很容易以为入口坏了；现在整张来源卡片都能点"),
                .init(kind: .fixed, text: "修文件选择器偶发不弹：它挂在按步骤切换的内容视图上，那层视图一重建，正在呈现的选择器会被系统收掉"),
                .init(kind: .fixed, text: "修备份文件在文件 App 里灰着选不了：按扩展名收窄类型时，Days Matter 备份出来的「包」不匹配任何类型，会被系统禁选"),
                .init(kind: .improved, text: "选到「包」也能读：在包里按扩展名优先级逐个试，跳过说明文件和封面图"),
                .init(kind: .improved, text: "在文件 App 里按取消不再被当成「读取失败」")
            ]
        ),
        VersionRecord(
            version: "1.72",
            previous: "1.71",
            date: "2026-12-08",
            changes: [
                .init(kind: .added, text: "新增第三种接法：直接读 Days Matter 的备份文件（.idmbak / .idmbaks / .dmabak）。在 Days Matter 的「设置 → 数据导出」里备份到本机，存到「文件」后选进来即可"),
                .init(kind: .improved, text: "备份文件比 .ics 准得多：农历标记、每年重复、分类配色、置顶都是原样带过来的，不用靠「每年落在不同公历天」反推农历"),
                .init(kind: .improved, text: "回收站里的日子和已删除的条目会被自动过滤，不会把删掉的又加回来"),
                .init(kind: .improved, text: "备份和 .ics 共用同一套去重键：先导过 .ics 再导备份，不会变成两套"),
                .init(kind: .improved, text: "认不出文件时会报出文件开头 16 个字节和大小，方便判断是加密方式变了还是文件没拷完")
            ]
        ),
        VersionRecord(
            version: "1.71",
            previous: "1.70",
            date: "2026-12-08",
            changes: [
                .init(kind: .added, text: "纪念日可以接入 Days Matter 了。Days Matter 没有公开 API，但它官方给了 iCal 导出：在它的「设置 → 数据导出」里选「导出为 iCal(.ics)」，把邮件里的 .ics 存到「文件」，再在「我的日子」里点左上角的下载图标导入"),
                .init(kind: .added, text: "第二种接法：直接从系统日历读。在 Days Matter 里打开「日历同步」（或用系统日历导一次 .ics），回到这里选那本日历即可，不用来回传文件。只收全天事件 —— 会议、提醒这类带时间的不算「日子」"),
                .init(kind: .improved, text: "农历生日会被认出来：Days Matter 导出的农历日子是一串按年预展开的公历条目，导入时按「同名、每年落在他公历的不同天、农历月日一致」合并回一条「按农历」的纪念日，不是一年一条"),
                .init(kind: .added, text: "导入前先看预览：逐条列出名称、日期、是否每年、合并了几条，能勾掉不要的；库里已经有同一条的标「已存在」且默认不勾，勾了只更新不新增 —— 重复导入同一份文件不会变成两套"),
                .init(kind: .improved, text: "导入的日子不打开任何提醒，避免一次进来几十条通知；颜色按色板轮着上，封面和分类 .ics 里没有，导入后可在编辑里补"),
                .init(kind: .improved, text: "窗口换行（CRLF）不再是坑：本地仓库关掉 core.autocrlf，project.yml 与工作流固定 LF —— 1.68 那次产物名非法就是因为它被写成了 CRLF")
            ]
        ),
        VersionRecord(
            version: "1.70",
            previous: "1.69",
            date: "2026-12-07",
            changes: [
                .init(kind: .improved, text: "日历上的经期标记从「淡粉半透明圆盘」改成实心粉色，用的就是经期跟踪页那个粉（#F26D96）。原来的 0.3 透明度在浅色底上发灰、看着发脏；现在数字和农历都改成白字压在实心粉上，农历照常显示"),
                .init(kind: .added, text: "「今天」的空心环与数字新增 6 套配色：浅紫（默认）/ 晴蓝 / 薄荷 / 蜜桃 / 琥珀 / 天青，在「日历设置」里点色卡切换。浅色、深色外观各有一套色值，跟随系统自动切换"),
                .init(kind: .improved, text: "日历页的配色统一跟着所选方案走：选中日期的底色、节假日的文字、「回今天」的提示，原来都固定用系统蓝（和经期的玫红冷热撞色），现在和今日环同色系，换一套配色整页一起变"),
                .init(kind: .improved, text: "预测经期的虚线圈加重一档（0.55 → 0.8）：实心盘变深之后两者主次差太多，虚线几乎看不见")
            ]
        ),
        VersionRecord(
            version: "1.69",
            previous: "1.68",
            date: "2026-12-07",
            changes: [
                .init(kind: .fixed, text: "1.68 上日历能显示、但左右滑翻月「啪一下」直接换掉、没有滑动动画：1.68 把过渡进度的静止态从 0 改成了 1，而动画本身就是把进度从 0 推到 1 —— 于是 spring 从 1 算到 1，区间是空的。现在静止态回到 0（位移仍由「没有旧月份快照就恒为 0」兜住，不会再出现整块不见），并且翻月时先让出一帧、等新月被摆到屏幕外那一帧真正画出来，再启动 spring，旧的向一侧滑出、新的从另一侧滑入"),
                .init(kind: .improved, text: "把「动画起点必须是已经画在屏幕上的那一帧」写进了注释与自检：同一轮更新里连写两次位移，SwiftUI 只会拿上一帧当起点，两次状态会被合成一次提交，动画就消失了"),
                .init(kind: .improved, text: "在任务编辑页改日期后，也会让整个通知窗口重算一遍（和拖拽改期同一条路）。以前只重排被改的那一条：系统只保留最近 64 条待发通知，把任务改到更远的日子时它会被后面的一批挤掉，到点一声不响"),
                .init(kind: .added, text: "发版检查单补了两节：「改期后的提醒（普通 / 紧急）」与「UI 与基本功能冒烟」，并把三条双向同步、共享清单紧急闹钟、改期提醒的代码断言做成静态自检脚本，每版提交前先跑一遍")
            ]
        ),
        VersionRecord(
            version: "1.68",
            previous: "1.67",
            date: "2026-12-07",
            changes: [
                .init(kind: .fixed, text: "1.67 上日历整块不见了（只剩「日 一 二 …」那行星期，下面一大片空白）：上个月滑出、新月份滑入的位移是按「进度 0 → 1」算的，而 1.67 在静止时把进度留在了 0 —— 等于把整个月的 42 格一直推在屏幕外，再被裁剪掉。现在静止态换成「新月在位」的 1，位移归零，日历正常显示"),
                .init(kind: .improved, text: "顺手把「静止必须是 0 位移」写进了位移公式本身：没有旧月份快照时位移恒为 0，即使进度状态被系统意外打断、清掉，日历也不会再整块消失"),
                .init(kind: .improved, text: "翻月动画被中途打断（切后台、连续快速翻页）时的兜底：以前只在超过 1 秒后放行，可能带着半截位移停在旁边；现在放行前先把旧月份快照和进度清干净，新的一页一定从正中间开始")
            ]
        ),
        VersionRecord(
            version: "1.67",
            previous: "1.66",
            date: "2026-12-07",
            changes: [
                .init(kind: .fixed, text: "日历左右切换月份时的重影彻底修掉：以前用的是视图身份切换 + 系统滑动过渡，在列表行里它不会真的把两个月并排平移，而是把新旧两份**叠在同一个位置**——同一格里出现「3 8」「4 9」「5 10」两套日期，农历也糊在一起，标题的两个月份同样叠着。现在过渡完全自己算位移：旧月份往一侧滑出、新月份从另一侧滑入，滑完就把旧的丢掉，一格永远只有一个数字"),
                .init(kind: .improved, text: "翻月的动画更连贯：以前内容先变、再等动画追上来，中途还会露出上个月的数字；现在是「滑到一半换内容」，新月一出现就已经在它该在的位置上，滑动中途不再有半截错位"),
                .init(kind: .improved, text: "月历网格固定为 6 行（只有 5 周的月份用下个月的日期补齐）：以前 5 周 / 6 周的月份切换时，整页内容会突然上下跳一格，翻月那一下看着像界面抖了一下"),
                .init(kind: .fixed, text: "导航栏的月份标题不再抖：以前标题右边那个「↺今天」出现 / 消失会把标题挤得左右移动，月份数字的滚动过渡还会和新旧两份文字叠在一起。现在提示改成不占位的浮层，标题始终居中"),
                .init(kind: .improved, text: "点相邻月的日期、点纪念日跳转、点标题回今天，都改成同一套横向推移，不再是「这个瞬间跳、那个滑一下」")
            ]
        ),
        VersionRecord(
            version: "1.66",
            previous: "1.65",
            date: "2026-12-07",
            changes: [
                .init(kind: .fixed, text: "里程碑提醒以前根本点不出来、也不知道怎么加：那一行右侧只有一个 12pt 的小铃铛，点一下是直接开关，没有任何菜单。现在整行都是热区，点一下弹菜单选「当天提醒 / 提前 1 天 / 提前 3 天 / 提前 7 天」，当前那一条会标出来，还能一键关掉；已经达成的里程碑不再给入口（那天已经过去，排了也不会响）"),
                .init(kind: .improved, text: "里程碑提醒会显示提前量（如「3 天前」＋实心铃铛），第一次开启时补弹系统通知授权，避免提醒排进去了、到点却一声不响"),
                .init(kind: .fixed, text: "日历页的经期标记改成和「今天」那个环同圆心、同直径的半透明圆盘：以前是只围住数字的小实心圆，圆心比今日环高半行农历，同一天时就是一个环里套了个偏上去的圆。现在圆盘透明度 0.3，农历那行字压在圆盘上照样看得清，浅色外观下数字 / 农历改用主色，不会出现白字压浅粉"),
                .init(kind: .added, text: "日历页恢复了「滑下去也知道在看哪一天」：月历整块滚出屏幕后，导航栏下面会浮出一条吸顶整周条——左边是选中的日期和星期（点一下回到顶部月历），右边是本周七天，选中 / 今天 / 经期三种标记都在，可以直接点别的日子换天"),
                .init(kind: .fixed, text: "周视图的纪念日格以前只要本周命中一条，就只显示这一条，另外几条整块消失（3 条变 1 条）。现在永远显示全部，落在本周的排最前面，条数恒定"),
                .init(kind: .fixed, text: "已经过去的纪念日不再显示成「-1,394 天」：日历、周视图、纪念日管理页统一成「已经 1,394 天 / 还有 9 天 / 今天」，负数和中英文千分位都不再出现"),
                .init(kind: .improved, text: "日历页「纪念日 · 倒计时」标题右侧去掉了重复的「N 项」，只保留不是今天时的「按 12月9日」提示；「这一天」小标题补上了星期几")
            ]
        ),
        VersionRecord(
            version: "1.65",
            previous: "1.64",
            date: "2026-12-07",
            changes: [
                .init(kind: .fixed, text: "日历页「今天」的圆环和经期实心圆挤在一起、农历还被切掉一截：环原来只比数字大一点，而且宽度不足。现在「今天」的环放大到能把「数字 + 农历」整块框住，经期圆缩在环内并和数字同心——实心圆是经期、外环是今天，同一天是「玫红实心 + 外圈环」，两种标记同时看得见"),
                .init(kind: .improved, text: "手动选中的日期从圆角方块改成圆形，直径和「今天」的环完全一致，选中和今天不再是一大一小两种形状"),
                .init(kind: .fixed, text: "日历页上下滑动的卡顿彻底解决：以前上半部分是不动的日历 + 手写的上下拖拽、下半部分是列表，两套手势各管各的。现在月历网格就是列表的第一行，整页只有一个原生滚动容器——在哪儿起手都是同一套滑动，不再有手势裁决和逐帧改高度"),
                .init(kind: .improved, text: "纪念日倒计时的天数改为按「当前选中的日期」计算：以前不管点开哪一天，显示的永远是相对今天的天数。不是今天时，标题右边会标一句「按 12月7日」，避免误解"),
                .init(kind: .added, text: "里程碑新增「带 77 的天数」：77、177、277 … 777、1077、1277 … 一直到 7777，和原来的整百 / 周年节点一起去重排序"),
                .init(kind: .added, text: "里程碑可以单独加提醒：详情页每个还没到的里程碑右侧有铃铛，打开后到那天按纪念日设置的时刻发通知（最多同时排 8 条，避免挤掉其它提醒）"),
                .init(kind: .improved, text: "纪念日首页「我的日子」挪进导航栏，和右上角「+」同一高度，省掉原来那 60 多点的大标题行；置顶数量以一个小胶囊跟在标题后面"),
                .init(kind: .added, text: "新增、编辑纪念日可以按农历记录：选农历月和农历日，自动换算成公历；打开「每年重复」后，每年都会换算到当年对应的农历那天，不再是固定的公历月日")
            ]
        ),
        VersionRecord(
            version: "1.64",
            previous: "1.63",
            date: "2026-12-07",
            changes: [
                .init(kind: .improved, text: "日历页顶部的「2026年12月」挪进了导航栏，和左右两个圆钮同一行、字号从 26pt 收到 17pt：以前顶部空出一整行只放一个大标题，白占四十多点高度。点标题依然是回到今天"),
                .init(kind: .improved, text: "「今天」的标记改成竖向胶囊框，把日期下面的农历一起包进去：以前是一个只围住数字的圆环，农历落在环外正下方，看着像被甩在外面。现在数字和农历都在框里，并且和经期的玫红实心圆彻底分开——实心圆是经期，描边框是今天"),
                .init(kind: .fixed, text: "日历页上下滑动卡顿、掉帧：页面整体挂了一个并行的拖拽手势（用来上下滑收起月历），任务列表滚动时每一帧都要喂它做手势裁决，滚动拿不到系统原生快路径。现在这个手势只挂在日历区域上，列表只由系统滚动接管"),
                .init(kind: .fixed, text: "月历 42 个格子在每一帧里都重算一遍农历和经期：尤其「预测经期」每格读一次就把全部记录重新排序、算一遍加权平均，一帧 42 遍全量统计。现在改成一次算清、存成模型数组，只在换月 / 经期记录变化 / 节假日加载完时重算"),
                .init(kind: .fixed, text: "日历页在任务列表里又铺了一层页面底色画布（外层已经铺过一次），开了自定义底图时要多合成一张 1600px 的图。现在列表只把系统分组底色去掉，背景由外层统一提供"),
                .init(kind: .improved, text: "月份标题不再每次重绘都新建一个日期格式化器，改成全局缓存；收起成周视图时的标题也从「12月6日 - 12月12日」缩短成「12月6日 - 12日」")
            ]
        ),
        VersionRecord(
            version: "1.63",
            previous: "1.62",
            date: "2026-12-07",
            changes: [
                .init(kind: .fixed, text: "任务详情里长标题只显示一行、后半句被省略号吃掉。标题输入框改成可换行（最多 5 行），再长就自己滚动，内容能完整看到"),
                .init(kind: .fixed, text: "添加多张图片后在全屏查看器里左右滑不动，只能关掉再点下一张缩略图：挂在图片上的拖拽手势把横向拖动吃掉了。现在只在放大状态下才接管拖动，没放大时左右滑就是翻页"),
                .init(kind: .improved, text: "图片清晰度明显提升：以前最长边压到 1400px / JPEG 80%，截图里的字全糊。现在 2400px / 90%，单张约 300~700KB，放大后能看清文字；查看器也改成解码一次复用，缩放和翻页不再一卡一卡"),
                .init(kind: .fixed, text: "周视图里页面底图（自定义照片 / 星空这类内置图案）完全看不见：格子铺了一层不透明的页面底色，把底图整块盖住。现在格子透明，底图能透到每个日期格里"),
                .init(kind: .fixed, text: "系统是浅色模式时，周视图一片「深底 + 深字」，几乎什么都看不见：格底用的是固定的深色主题色，而文字用的是浅色外观的黑字。现在格底交给页面底色，今日胶囊的字色也改成跟随外观取反"),
                .init(kind: .improved, text: "页面底色默认值跟着外观走：以前没手动选过也默认「石墨」，系统浅色模式下设置里显示石墨被选中、画面却既不是石墨也不是浅色。现在深色外观默认石墨、浅色外观默认「浅色」第一个（樱粉）"),
                .init(kind: .fixed, text: "今天正好是经期日时，今天的标记会被玫红实心圆吞掉，跟旁边的经期日长得一模一样。现在「今天」的圈改成文字主色描边、永远画在白天的圆外面，经期 / 预测 / 普通三种状态下都能一眼认出今天。经期页的月历同样处理"),
                .init(kind: .improved, text: "日历页顶部重做：标题直接显示「2026年12月」，点标题即回到今天（不在本月时旁边给一个「今天」提示）；删掉左右切换箭头（手势滑动已经够用）和那个几乎点不到的收起箭头（底部「上滑收起为当前周」本来就是同一件事）"),
                .init(kind: .added, text: "日历日期字号调大一档（16 → 18pt），并在「日历设置」里加了 4 档字号（小 / 标准 / 大 / 特大）与实时预览，格子高度跟着字号一起变")
            ]
        ),
        VersionRecord(
            version: "1.62",
            previous: "1.61",
            date: "2026-12-07",
            changes: [
                .init(kind: .fixed, text: "双向同步偶尔慢半拍：提醒事项的 `fetchReminders` 是异步的，以前发出请求就当同步完成，`isSyncing` 立刻放掉，两轮回调可能同时 `apply`；而且同步进行中如果系统又发一次变更，那一笔会被直接丢掉。现在拉取串行化、带完成回调与 20 秒超时兜底，忙的时候把补拉排队，不再漏事件"),
                .init(kind: .fixed, text: "只给了「仅添加」权限时可能误删本地任务：`writeOnly` 能写不能读，拉取会静默返回空，再走「系统里没有就删本地」就会把从系统同步来的任务成批清掉。现在只认「完整访问」，权限不够时在设置页明确提示"),
                .init(kind: .fixed, text: "健康同步正在跑的时候，如果在健康 App 里又记了一笔，这一笔会被 `guard !isSyncing` 直接丢掉，得等下一次回前台才出现。现在排队，这一轮结束后 0.9 秒自动补拉；同时关掉经期开关会真正停掉 HealthKit observer，不再后台唤醒"),
                .init(kind: .improved, text: "系统日历真正按你选的来：以前「写入位置」选了别的日历，日程还是永远写进 FlowTask 日历、也只从 FlowTask 日历往回拉。现在按日历标识精确写入，并一并拉取本地任务选过的那些日历"),
                .init(kind: .improved, text: "共享清单 / 同名清单按 `calendarIdentifier` 精确写回，不再只靠清单名字猜；两个同名清单也不会写串"),
                .init(kind: .improved, text: "共享清单里别人建的紧急任务：拉进来后除了补排全屏闹钟，还会让本地通知窗口重算一次，B 这边「普通提醒 + 全屏闹钟」都齐"),
                .init(kind: .fixed, text: "任务多选时左上角同时出现系统返回箭头和「退出多选」的 X，两个圆钮叠在一起。现在多选期间把返回箭头藏掉"),
                .init(kind: .added, text: "前台每 90 秒兜底对账一次，不完全依赖 EventKit / iCloud 的变更通知；新增「每版必查」同步清单与 16 项静态自检脚本，发版前跑一遍")
            ]
        ),
        VersionRecord(
            version: "1.60",
            previous: "1.59",
            date: "2026-12-06",
            changes: [
                .init(kind: .improved, text: "删除确认框不再卡：以前点「删除」后，面板会停在半透明状态将近一秒才消失（遮罩和面板分两次入场、面板还用了毛玻璃材质）。现在确认层常驻、只做 0.13 秒的淡出，落库与撤销通知/闹钟全部挪到退场之后，视觉上一点不拖"),
                .init(kind: .added, text: "任务列表也加上了删除确认：侧滑「删除」以前是一划就没了，现在和长按菜单走同一个确认框，批量删除同样用它"),
                .init(kind: .improved, text: "日历设置按钮挪到导航栏右上角，和左上角的经期入口成对，月份那一行不再挤着五个按钮"),
                .init(kind: .added, text: "新增「页面底图」（设置 → 外观与底色 → 页面底图）：可以选一张自己的照片铺满整个 App，也可以用内置的星空 / 小雏菊 / 云朵 / 圆点；「底色覆盖」滑杆控制浓淡，卡片仍是实色，字不会被图吃掉"),
                .init(kind: .added, text: "App 图标新增三套可爱款：星夜（星星 + 月亮）、奶黄星（小雏菊）、晴空云（云朵），每套都有纯心形和小鹿角两种样式，现在一共 18 套"),
            ]
        ),
        VersionRecord(
            version: "1.59",
            previous: "1.58",
            date: "2026-12-06",
            changes: [
                .init(kind: .added, text: "设置 → App 图标：六种配色（樱粉 / 肉色 / 雾紫 / 奶油 / 薄荷 / 雾蓝）随便换，每种还带一个「小鹿角」版本 —— 白色心形头顶长出一对分叉的小角，角尖朝上。点一下立刻生效，主屏、App 资源库、设置里的图标一起变，App 内的任务和数据完全不受影响"),
                .init(kind: .improved, text: "图标整体重做：原来是蓝底白勾，现在换成柔和的渐变底 + 白色心形 + 心形里镂空的对勾，心形带一点点底色渐变和柔和投影，小尺寸下也不糊；六套配色统一版式，只是底色不同"),
                .init(kind: .added, text: "换图标时如果没有立刻变化，长按主屏任意图标进入抖动状态就能看到新的（iOS 有时会缓存旧图标）"),
            ]
        ),
        VersionRecord(
            version: "1.58",
            previous: "1.57",
            date: "2026-12-06",
            changes: [
                .init(kind: .fixed, text: "推送通知只看得到任务名、看不到时间：以前标题固定写「任务提醒」、正文只有任务名，锁屏上第一行看起来像 App 名字，也完全看不出这条提醒是几点。现在标题就是任务本身，正文写「今天 20:00（提前 10 分钟）」这样的时刻；纪念日、位置提醒也一并统一"),
                .init(kind: .fixed, text: "纪念日 / 倒计时日加了背景照片之后，顶部的关闭、置顶、编辑三个按钮被顶到状态栏上（压在时间上）而且点不动：那张铺满屏幕的模糊照片当时是页面里的一个图层，它一出现就把整个页面往安全区外面顶。现在它只当背景画，不参与布局，三个按钮稳稳落在安全区里，热区也补到了 44pt"),
                .init(kind: .fixed, text: "创建任务面板弹出 / 收起都慢半拍：收起时以前跟着系统键盘通知里报的时长走，第三方输入法报得比实际长得多，于是键盘早就没影了、面板还在半空慢慢滑；现在进出都固定 0.20 秒，面板先落位、键盘随后收"),
                .init(kind: .added, text: "日历页右上角多了一个设置入口：可以选「每周第一天」是周日还是周一，表头顺序和 1 号前面的空格会一起变；日历月历、经期日历都跟着走（周视图的起始日仍单独在设置里调）"),
                .init(kind: .improved, text: "经期预测和「健康」里的日期对不上（差一天）：健康不开放它的预测结果，只能本机推算。现在周期平均值改成「越近的周期权重越大」的加权平均，和健康的口径更接近；周期卡片下面会写清依据（上次哪天开始、按几个周期平均多少天）"),
                .init(kind: .added, text: "设置 → Apple 健康 → 预测口径：觉得还是差一两天，可以把周期长度固定成和健康一致的数字，预测日期立刻对齐；这一页也会列出上次开始日、参与平均的周期数、预计下次开始日"),
                .init(kind: .improved, text: "去掉纪念日板块的「待机卡片」：入口从纪念日首页与周视图的长按菜单里一并移除了"),
            ]
        ),
        VersionRecord(
            version: "1.57",
            previous: "1.56",
            date: "2026-12-06",
            changes: [
                .init(kind: .fixed, text: "共享清单里别人建的紧急任务，在自己手机上只有普通通知、没有全屏闹钟：全屏闹钟是**每台设备各自排**的独立闹钟，不跟着提醒事项同步。以前只有「用户自己新建 / 改期 / 勾紧急」时才会排，而从系统提醒事项拉进来的任务（共享清单里的那种）走的是纯导入路径，从来没排过。现在导入完成后会对一遍账，把本机该有的紧急闹钟补上、不该留的撤掉"),
                .init(kind: .fixed, text: "跨设备提醒时刻终于一致了：提醒事项里没有「提前几分钟」这个字段，以前导入一律按「到点才响」处理。现在从系统闹钟的绝对时间反推提前量（A 设提前 10 分钟，B 读回来也是 10 分钟），紧急任务两边同时响"),
                .init(kind: .added, text: "运行诊断的提醒排程里多了一行「全屏闹钟 已排 N 条 / 紧急 M 条」，每条紧急任务后面还会多一个闹钟图标：绿色实心 = 这台手机确实挂上了全屏闹钟，红色空心 = 没挂上"),
            ]
        ),
        VersionRecord(
            version: "1.56",
            previous: "1.55",
            date: "2026-12-05",
            changes: [
                .init(kind: .fixed, text: "纪念日 / 倒计时日的详情页加完照片之后版式错乱：信息行只剩左边的标题，右边的值被挤到屏幕外，卡片右边缘也一起跑出屏幕。原因是整页宽度当时是「被内容撑出来的」，一张纵向照片按填充方式放大后能把整列推宽 100 多点；现在列的宽度在页面开头就算好钉死，照片自己关在一个固定尺寸的盒子里裁切，谁都撑不宽"),
                .init(kind: .improved, text: "纪念日详情页换成参考版式：一张大圆角封面卡打头（照片 / 主题渐变 / 自选色都铺在卡里），标题、大数字、公历农历压在卡上；下面是朴素的「起始日期 / 农历 / 重复 / 下一次」，再往下才是里程碑与提醒"),
                .init(kind: .added, text: "点封面卡可以全屏看照片：黑底、照片等比完整显示、点一下退出，不再为了看整张图去相册里翻"),
                .init(kind: .improved, text: "有照片时整页背后多一层同图的模糊暗底：照片的氛围还在，但所有文字都落在干净的底色上，不会再出现「白字压亮照片」看不清"),
                .init(kind: .improved, text: "封面操作从磨砂胶囊改成一行明确的小按钮：用照片做封面 / 换一张封面 / 移除封面 / 看大图，深色浅色两套主题下都读得清"),
            ]
        ),
        VersionRecord(
            version: "1.55",
            previous: "1.54",
            date: "2026-12-05",
            changes: [
                .init(kind: .fixed, text: "创建任务面板弹入不再「先空一下再追上来」：以前面板一直等键盘把高度报过来才动，而键盘升起时会先报一个只有候选栏那么高的临时值，面板被拽一下、等最终高度到了再抬一次。现在点加号的那一刻就按上次记住的键盘高度起步，真实高度只做一次 6pt 以内的微调"),
                .init(kind: .fixed, text: "面板挂载后的第一帧不再在屏幕底部闪一下：起始位移改成屏幕外，以前是 60（还在屏幕里），紧接着又跳回屏幕外重新升一次"),
                .init(kind: .fixed, text: "面板底下多铺了一段同色的「尾巴」藏在键盘后面：键盘顶部两个圆角外侧的缺口永远填满，面板比键盘先到位时也不会露出黑缝"),
                .init(kind: .added, text: "在日历里选中 12.16 再写「晚上9点测试」，现在记成 12 月 16 日 21:00，不再是今天。「只写钟点 / 时段」的话按选中的那天算，写了「明天 / 周五 / 16号」的仍按词本身的语义走"),
                .init(kind: .improved, text: "纪念日详情改成整页全屏：照片铺满屏幕、大数字压在照片上，没有导航栏，下面的信息是磨砂卡片，滚动时照片固定不动；右上角换成关闭 / 置顶 / 编辑三个悬浮按钮"),
            ]
        ),
        VersionRecord(
            version: "1.54",
            previous: "1.53",
            date: "2026-12-05",
            changes: [
                .init(kind: .fixed, text: "改期后到点不提醒：系统每个 App 只能留 64 条待发本地通知，超出的会被静默丢掉。改成按「紧急优先、其次时间由近到远」重排整个窗口，紧急任务永远占得住名额"),
                .init(kind: .added, text: "设置 → 运行诊断里新增「提醒排程」：逐条列出该提醒的时间和系统队列里到底有没有这条，红叉就是排不进去的那条"),
                .init(kind: .fixed, text: "全屏闹钟排程失败不再被静默吞掉，原因会写进诊断"),
                .init(kind: .improved, text: "耗电：切到后台不再做 EventKit 全量同步；自己写入触发的变更不再引发第二次全量拉取；健康经期改按小时投递；步骤日志写盘间隔 0.35 秒改成 2 秒"),
                .init(kind: .improved, text: "纪念日详情页第一屏就能换背景图（从相册选 / 移除），不用再进编辑表单里翻"),
            ]
        ),
        VersionRecord(
            version: "1.53",
            previous: "1.52",
            date: "2026-12-05",
            changes: [
                .init(kind: .fixed, text: "创建任务面板弹入不再「弹两下」：以前点加号时面板先自己往上爬一小段（那一帧键盘高度还是 0），键盘升起来以后再爬第二段，两段错开半拍。现在入场只有一次位移，就是跟着键盘一起抬起来"),
                .init(kind: .fixed, text: "面板左下角、右下角终于和键盘接上了：键盘顶部圆角半径约 30pt，弧线外侧那一条三角一直是黑的。补片以前按键盘高度算尺寸（键盘没升起来时是 0，等于没画），现在用固定尺寸、画在面板之上"),
                .init(kind: .fixed, text: "面板弹出瞬间那一下卡顿：EventKit 的权限查询和清单枚举原本在 0.12 秒时跑，正好压在动画中段，现在挪到落位之后（0.55 秒）"),
                .init(kind: .fixed, text: "周视图左上角的「本周纪念日」格子底色和别的格子不一样，现在统一成页面底色"),
                .init(kind: .fixed, text: "在「健康」里记的经期进不来了：以前只在回到前台那一下对账，而那个时点不一定发生；现在订阅了健康数据变化，系统一改就补一趟同步"),
                .init(kind: .fixed, text: "被「取消」过的日子不再永久挡住健康数据：只要健康里有不是本 App 写的样本，就以健康为准，把那天的取消痕迹撤掉"),
                .init(kind: .fixed, text: "「在健康里记了但读不到」现在会直接说明原因，提示去健康 App 里打开读取权限（读和写是两个开关）"),
                .init(kind: .improved, text: "同步加了 25 秒超时兜底：上一轮如果卡在 HealthKit 回调上，不会再让之后每一轮同步都静默跳过"),
            ]
        ),
        VersionRecord(
            version: "1.52",
            previous: "1.51",
            date: "2026-12-04",
            changes: [
                .init(kind: .fixed, text: "经期页点日期终于「点一下就亮」：以前顶部卡片当场就变，日历上的粉色圈却要等 1 秒多才出现（录屏里四下点击全是这个节奏）。现在点完当场把结果按在网格上，库里追上来再换回真值，手感跟点开关一样"),
                .init(kind: .fixed, text: "周视图两行标题不再被竖着切掉半截：第二行原先只露出上半行笔画，现在卡片按真实行数长高"),
                .init(kind: .fixed, text: "日历格子里的节假日名不再挤到截断：「春节（休）」只留「春节」，括号里的休 / 班标记去掉，一行三个字刚好"),
            ]
        ),
        VersionRecord(
            version: "1.51",
            previous: "1.50",
            date: "2026-12-04",
            changes: [
                .init(kind: .added, text: "浅色底再多四套：奶油、薄荷、雾蓝、月白。加上原来的樱粉 / 肉色 / 雾紫一共七套，都是低饱和的淡色，白天看久了也不刺眼"),
                .init(kind: .improved, text: "色块按每行四个折行，七个浅色不再挤成一条细线"),
            ]
        ),
        VersionRecord(
            version: "1.50",
            previous: "1.49",
            date: "2026-12-04",
            changes: [
                .init(kind: .improved, text: "经期页点日期不再卡：步骤日志改成「攒着批量写」，以前每记一步都要同步刷一次磁盘，一次点击五六步、几十毫秒全花在 fsync 上"),
                .init(kind: .improved, text: "从日历进「经期跟踪」不再慢半拍：进入时那次全量健康同步推迟到推入动画结束之后，不再和转场抢主线程"),
                .init(kind: .improved, text: "周视图勾选完成 / 取消完成不再卡顿：勾选只改内存状态先让行重排，通知中心增删、闹钟、定位围栏、下一次重复任务的创建统一推迟到动画之后"),
                .init(kind: .improved, text: "日历格子清爽了：去掉日期下方的事件文字和彩色小横条，只保留农历 / 节气，节假日名只在「节假日」类订阅日历里取，且不超过 6 个字"),
                .init(kind: .fixed, text: "翻到别的月份时，同号的日期不再带「已选中」标记 —— 换月只换看哪个月，不动选中日期"),
                .init(kind: .added, text: "纪念日页拆成「纪念日」「倒计时日」两个板块，每张卡片右下角新增置顶按钮（置顶后提到板块最前、换成大卡片）；修掉没选主题时「深灰字压深灰底」读不出字的问题"),
                .init(kind: .added, text: "新增三套浅色底：樱粉、肉色、雾紫。选中时自动切到浅色外观，卡片转白底、文字转深"),
                .init(kind: .improved, text: "设置页改成分组目录：外观与底色、通知与提醒音、同步、Apple 健康、视图与操作、数据、维护，每项点进去才是具体开关，右侧顺带显示当前状态"),
                .init(kind: .fixed, text: "日历页新建任务不再默认带上「现在几点」：不填时间点时只记日期（列表显示「今天」而不是「今天 22:52」，周视图显示「全天」）；快捷菜单与键盘的起落曲线也统一成同一条"),
            ]
        ),
        VersionRecord(
            version: "1.49",
            previous: "1.48",
            date: "2026-12-04",
            changes: [
                .init(kind: .fixed, text: "修掉记经期后闪退的真正原因：Apple 规定 `menstrualFlow` 样本必须带 `HKMetadataKeyMenstrualCycleStart` 元数据——一次经期用多个样本记录时，第一片设 true、其余每片都要设 false。以前只有第一天设了 true，其余天干脆不带这个键，HealthKit 因此在写入时抛 `_HKObjectValidationFailureException`，而这是 Objective-C 异常，Swift 的 try/catch 接不住，进程当场被杀。现在这个键由样本构造参数强制带上，不可能再漏"),
                .init(kind: .improved, text: "所有写入 / 删除都过一层 Objective-C 异常护栏：以后健康再因为任何校验问题拒绝，只会显示「同步失败」，不会再让 App 退出"),
                .init(kind: .improved, text: "「无经量」占位样本同样补齐必需元数据，取消某一天、覆盖别人记的样本这两条路径也一并走通"),
            ]
        ),
        VersionRecord(
            version: "1.48",
            previous: "1.47",
            date: "2026-12-04",
            changes: [
                .init(kind: .added, text: "内置崩溃捕获与步骤日志：ObjC 异常（SwiftData / HealthKit / UIKit 最常见的一类）会记下名称、原因和调用栈；Swift 运行时崩溃（数组越界、fatalError）会留下信号名。所有关键步骤（建库、首帧、预热、点日期、落库、同步的每一段、写回健康）都会同步写进磁盘，崩溃时不会丢"),
                .init(kind: .added, text: "设置 → 运行诊断：直接看「上一次崩溃」和「崩溃前最后几步」，可一键复制 / 分享；日志同时复制到「文件 → 我的 iPhone → FlowTask」，不依赖 Mac 也能取出来"),
            ]
        ),
        VersionRecord(
            version: "1.47",
            previous: "1.46",
            date: "2026-12-04",
            changes: [
                .init(kind: .fixed, text: "闪退的最后一环：`com.apple.developer.healthkit` 只写在 project.yml 的能力声明里，CI 出的是未签名 IPA，用免费 Apple ID 自签时这项能力必然被剥掉。而 HealthKit 缺能力时没有 error 通道——任何一次 `HKHealthStore` 调用都会以不可捕获的 ObjC 异常把进程带走。1.46 把调用推迟到首帧之后，崩溃只是从「首帧前」挪到「首帧后 0.2 秒」，用户看还是闪退。现在启动时先读安装包里的 `embedded.mobileprovision` 自查签名能力，缺 HealthKit 就整段停用健康同步，经期改为纯本机手动记录，界面写明原因"),
                .init(kind: .improved, text: "经期页 / 设置页的状态文案区分「设备不支持健康」和「安装包签名不含健康能力」，后者不再显示成一句含糊的「不支持」"),
            ]
        ),
        VersionRecord(
            version: "1.46",
            previous: "1.45",
            date: "2026-12-04",
            changes: [
                .init(kind: .fixed, text: "「不管哪个版本，打开就闪退」的真因：第一帧还没出来就去问系统。6 个服务对象是在首帧构建时才初始化的，其中「健康」在 init 里同步调了 `authorizationStatus(for:)`（EventKit、通知中心同理）。这一步没有 error 通道，在没有 `com.apple.developer.healthkit` 的自签安装包上只能以不可捕获的 ObjC 异常结束进程。现在 HealthKit / EventKit / 通知中心的实例与授权查询全部改成 `lazy` + 首帧之后（0.2s）的 `prepare()`，启动路径不再碰任何系统框架"),
                .init(kind: .fixed, text: "启动路径上的最后一个 `try!`：连内存库都建不起来时它会硬崩。现在改成可失败，建不出来就 `container = nil`，界面走恢复页——启动路径上不再有任何 trap（`try!` / 强解包 / `fatalError`）"),
                .init(kind: .fixed, text: "「数据每次启动都被搬走」：以前只要上次崩在第一帧之前就换库，可崩溃点往往跟数据库无关（系统框架、权限、UI），结果旧库被挪走、换空库、再崩一次，永远进不去。现在只有崩在「数据库」这一段才换库，别的原因不动数据"),
                .init(kind: .fixed, text: "启动瞬间那次 `scenePhase == .active` 会立刻触发一次全量同步（提醒事项 + 整年日历），把主线程压在首帧上。现在启动序列跑完（首帧 + 1.6s）之前不响应前后台切换触发的同步"),
                .init(kind: .added, text: "新增「启动恢复页」：连续两次崩在第一帧之前、或数据库彻底建不起来时，直接开一个不碰 SwiftData、不碰任何系统框架的最小界面，显示上次中断在哪一步、开库报错原文，并可以「备份并重建本地数据库」——不再出现「打不开也不能重装」"),
                .init(kind: .improved, text: "启动顺序改成首帧后分段执行：0.2s 系统框架预热、0.55s 播种与纪念日提醒重排、0.9s 依次申请通知 / 提醒事项 / 健康 / 闹钟 / 定位权限、1.6s 首次双向同步。任一环节失败只影响对应功能，不会把「打开 App」变成「打开就闪退」"),
                .init(kind: .improved, text: "开库失败会把系统报错原文记到磁盘，设置页与恢复页直接显示，不再只写「未知阶段」")
            ]
        ),
        VersionRecord(
            version: "1.45",
            previous: "1.44",
            date: "2026-12-04",
            changes: [
                .init(kind: .fixed, text: "点日期记经期仍会闪退：落库后那句后台任务没有 actor 标注，实际跑在后台线程上，却去读刚存进 SwiftData 的记录（`isAlive`、`recordDidChange`）。SwiftData 的模型不是线程安全的，跨线程读会直接把进程带走。现在这个任务明确跑在主线程，后台只拿纯值去清「健康」"),
                .init(kind: .fixed, text: "「每次打开都闪退」：`ModelContainer` 的某些失败路径是 `fatalError`，`try?` 接不住，所以「打不开就换空库」永远走不到。现在改成开库**之前**先判断——启动时用磁盘文件记下走到哪一步，如果上次连第一帧都没出来，这次先把旧库整套备份再换空库，App 一定能进"),
                .init(kind: .added, text: "新增「启动守卫」：区分「开库阶段崩了」和「用着用着崩了」，前者立刻换库，后者连续两次才换（不会因为手动强杀就清数据）；同时记录崩溃发生的阶段名，设置页可以看到上次中断在哪一步"),
                .init(kind: .improved, text: "同步过程分阶段留痕（读取健康 / 清理取消日 / 写入本地 / 写回健康），下次再出问题能直接看出卡在哪")
            ]
        ),
        VersionRecord(
            version: "1.44",
            previous: "1.43",
            date: "2026-12-04",
            changes: [
                .init(kind: .fixed, text: "记一次经期就闪退、之后每次打开都闪退：落库时「一天都不剩的记录」原来是丢给后台任务删的，删完那一帧月历还捧着已经失效的记录在读，读到就直接把进程带走。现在删除和保存放在同一次同步调用里做完，后台只拿日期去清「健康」，不再碰已经删掉的记录"),
                .init(kind: .fixed, text: "启动时如果数据库打不开（上次崩在写盘中途就可能这样），以前会直接闪退、用户连进 App 的机会都没有。现在会先把旧库整套备份到 Application Support/FlowTaskStoreBackup/ 再换一个空库起来，连空库都建不了就先用内存库；设置页会写明发生了什么、备份在哪"),
                .init(kind: .fixed, text: "启动时顺手做一次数据体检：天数越界、同一天两条、逐日经量串里的脏值、跨到几年前的取消名单，全部就地修好再让界面读"),
                .init(kind: .added, text: "上次启动异常退出时，这一次先暂停自动同步（避免同一个崩溃点反复把 App 打死），经期页 / 设置里点「立即同步」或「恢复」照常能跑"),
                .init(kind: .improved, text: "月历每一格都要问一次「这天取消过没有」，以前每次都去 UserDefaults 反序列化一遍；现在名单缓存在内存里，翻月、点日期明显更跟手"),
                .init(kind: .improved, text: "连续勾选超过 15 天时会按 15 天切段，不会再把超出的那几天反复建成新记录")
            ]
        ),
        VersionRecord(
            version: "1.43",
            previous: "1.42",
            date: "2026-12-04",
            changes: [
                .init(kind: .fixed, text: "在 App 里取消经期，苹果健康里还留着：删除原来只按记录里存过的样本 ID 删（只能删掉自己写的那部分），而且判断「是不是自己写的」只比了一个 bundle id。现在改成按日期区间清：自己写的样本删掉，删不掉的（健康 App 亲手记的、别的 App 写的）用一条「无经量」样本盖住，这一天不再算经期；每次同步还会再扫一遍取消日期，上一轮没删干净的也会被压下去"),
                .init(kind: .fixed, text: "日历视图里的「今天」不见了：之前只要这一天被逐日取消过就把整个标记（包括「今天」的蓝底）都跳过，现在「今天」只看日期，和经期状态无关，永远是实心圆"),
                .init(kind: .added, text: "日历界面改版：左上角大月份标题 + 年份 / 本周范围，右侧「今天」胶囊；日期格子改成「大号日期数字 + 农历 + 事件色条」，色条按任务 / 纪念日 / 系统日程分别着色"),
                .init(kind: .added, text: "接入 iOS 日历里的日程：整月的系统日程都会读进来（含「中国大陆节假日」这类订阅日历），节假日 / 全天日程的名字直接显示在日期下面，当天列表里排在任务一起，点开还能改标题与时间"),
                .init(kind: .improved, text: "经期页与「记录月经」的今天改成粉色空心圆框：圈在日期圈外面，和「这天是不是经期」区分开，取消过的今天也照样有这个框"),
                .init(kind: .improved, text: "「记录月经」右上角的数字原来写的是「所有记录一共多少天」（看着像不明所以的 179 天），现在改成当前月份「本月已记 N 天」"),
                .init(kind: .improved, text: "纪念日改版：首页变成「我的日子」—— 最近的一个做成置顶大卡片（已经 / 还有 N 天），其余是带类型、每年 / 正计时标签的卡片，右侧同样是天数；点进去有里程碑时间线（100 / 365 / 520 / 730 / 1000 天…），到了的标「已达成」，下一个高亮"),
                .init(kind: .added, text: "纪念日区分「已经 N 天」（过去的一次性日子）和「还有 N 天」（每年重复 / 未来的倒计时），不用再自己算")
            ]
        ),
        VersionRecord(
            version: "1.42",
            previous: "1.41",
            date: "2026-12-04",
            changes: [
                .init(kind: .improved, text: "经期页的月历现在能直接记：点一下日期圈 = 记为经期，再点一下 = 取消，改完立刻落库并写回「健康」，不用再进二级面板"),
                .init(kind: .improved, text: "日期数字画在圈里（实心玫红 = 经期、玫红虚线 = 预测、细圈 = 普通日期），一眼就能看清哪天是几号，和系统「健康」的选日样式一致"),
                .init(kind: .fixed, text: "「记录月经」面板打开、点日期时会「跳日期」：原来是一整条可滚动的 16 个月，滚动定位 + 懒加载 + 吸顶星期栏叠在一起会把位置顶歪。现在改成一屏一个月、左右滑动翻月，布局固定，点哪儿就是哪儿"),
                .init(kind: .improved, text: "二级面板底部经量那一行高度固定，勾选 / 取消时下面的按钮不会再上下跳；面板入口改名为「多选记录」，用于补记更早的月份"),
                .init(kind: .improved, text: "月历上属于上个月 / 下个月的那几个格子，点一下就是翻月，不用先点箭头")
            ]
        ),
        VersionRecord(
            version: "1.41",
            previous: "1.40",
            date: "2026-12-04",
            changes: [
                .init(kind: .improved, text: "经期记录方式重做：点「记录月经」打开一整屏月历，哪一天来了就点哪一天（再点一下取消），连续勾选的日子自动算成一次经期，右下角「保存」一次写回。可以往前翻 12 个月补记，也能看到后面 3 个月的预测"),
                .init(kind: .added, text: "月历里每一天都画成一个圈：实心带勾 = 已记录的经期，粉色虚线 = 按平均周期预测的经期，细圈 = 普通日期；今天多一个「今天」标注"),
                .init(kind: .added, text: "点中的那天可以在底部单独选经量（未标注 / 少量 / 中等 / 较多），照旧逐日写回「健康 → 经期跟踪 → 月经量」；新勾的一天会自动沿用隔壁那天的经量"),
                .init(kind: .improved, text: "经期页只留概览 + 「记录月经」入口 + 当月速览 + 健康连接 + 历史记录；当月的日子点一下就能跳进记录面板，历史记录长按可整次删除"),
                .init(kind: .fixed, text: "取消掉的日期不再留下任何标记（包括「今天」的圈）；整次删掉的记录，那几天也照样按普通日期显示"),
                .init(kind: .improved, text: "首次打开 App 仍然会申请一次「健康」授权；经期日记在日历视图的当天列表里同步显示「经期第 N 天 / 预计经期」")
            ]
        ),
        VersionRecord(
            version: "1.40",
            previous: "1.39",
            date: "2026-12-04",
            changes: [
                .init(kind: .fixed, text: "取消掉的日期在月历和日历页里仍然带着标记：一次经期只剩最后一天时，取消那一天会把整次记录收掉，记录一没就查不到「被取消」的痕迹，那天只好按普通日期画，而「今天」恰好是这一天时蓝圈 / 蓝底又冒了出来。现在取消痕迹会单独留一份（含整次记录被删掉的那几天），这些日子一律按普通日期显示，连「今天」的高亮也不再画"),
                .init(kind: .improved, text: "恢复某一天时会同时清掉取消痕迹，重新记为经期后照常着色、照常写回「健康」")
            ]
        ),
        VersionRecord(
            version: "1.39",
            previous: "1.38",
            date: "2026-12-04",
            changes: [
                .init(kind: .added, text: "经期页顶部新增「取消记录」：不用再点进历史记录 —— 打开后这一次经期的每一天都摆成小方块，点哪一天就取消哪天，再点一下恢复；整次都记错了就在同一页一次取消"),
                .init(kind: .added, text: "月历上的经期日期现在可以直接点：弹一个小菜单，取消这一天 / 恢复这一天 / 取消整次记录，改完立刻同步「健康」"),
                .init(kind: .fixed, text: "取消掉的那一天不再做任何标记：不着色、不加圈、不划线，就是普通的一天 —— 之前会掉回「今天」的样式，在经期页显示成蓝色圆框、在日历页显示成蓝色实心圆，看着像多了一个取消标记"),
                .init(kind: .improved, text: "主操作「今天开始 / 结束经期」改成整行按钮，「补记」「取消记录」并排在下一行，标题不会再被挤成小字")
            ]
        ),
        VersionRecord(
            version: "1.38",
            previous: "1.37",
            date: "2026-12-04",
            changes: [
                .init(kind: .added, text: "经期记录支持逐日取消：记错了某一天（比如想记 12月4日、手滑点成 12月3日），点开那次记录把那一天关掉即可 —— 只取消那一天，日历不再着色、「健康」里由 FlowTask 写入的样本也一并撤回，其余几天完全不受影响"),
                .init(kind: .added, text: "经期页的「今天」卡片多了「记为经期」开关：关掉即取消今天，整段都取消时这次记录自动收掉；编辑器里每天一行也各有一个开关，底部另有「取消整次记录」"),
                .init(kind: .fixed, text: "在「健康」里改经期不同步到 App：读取原来被「写入授权」把关（只给了读取权限就整段跳过），现在读取与写入分开判断；回到前台、进入经期页、进设置页都会先刷新一次权限状态"),
                .init(kind: .fixed, text: "在「健康」里删掉、或把开始日挪了一两天的经期，现在会跟着从 App 里消失 / 跟着挪过去，不再残留旧记录、也不会变成两次重复记录"),
                .init(kind: .fixed, text: "「待推送」标记卡死让健康改动再也进不来：写入失败或没有写入权限时会清掉标记并以健康为准；只给了读取权限时状态显示「只读连接」而不是「未连接」"),
                .init(kind: .improved, text: "经期页多一行同步明细（上一轮读到几段、写回几天）；一轮完全读不到数据时给出「清掉本机副本」的手动入口，不替用户自动删数据")
            ]
        ),
        VersionRecord(
            version: "1.37",
            previous: "1.36",
            date: "2026-12-04",
            changes: [
                .init(kind: .added, text: "新增「记录经期」总开关（设置 → Apple 健康、经期页里都有）：关掉后 App 完全不读写「健康」，日历不再标注经期、经期页只剩关闭说明，适合不想被经期功能打扰或只想测试任务功能时使用；本机已有记录原样保留，重新打开即恢复"),
                .init(kind: .added, text: "首次打开 App 就申请一次「健康」授权（排在提醒事项 / 日历授权之后，只在第一次问一次）：允许后经期自动双向同步，不用再进设置里找按钮。关着经期开关时不会弹"),
                .init(kind: .added, text: "「月经量」改成逐日双向同步：健康里的经量本来就是按天记的，现在补记 / 修改时可以逐天选量，也会把健康里每一天的量原样读回来；从健康读回来的经期不再给空档日凭空补一条样本"),
                .init(kind: .improved, text: "经期页新增「今天的经量」分段按钮，当天量一点即改，改完按天写回健康；连续点选会合并成一次同步，不会每点一下写一轮样本"),
                .init(kind: .improved, text: "历史记录里的经量不再是笼统一个「中等」：各天不同时显示「少量 2 天 / 中等 3 天」")
            ]
        ),
        VersionRecord(
            version: "1.36",
            previous: "1.35",
            date: "2026-12-04",
            changes: [
                .init(kind: .added, text: "接入 Apple 健康「经期跟踪」双向同步：读取系统里逐日的经期样本，按「连续天数 + 周期开始标记」聚成一次次经期；在 App 里补记或修改的经期会逐日写回健康，并给第一天打上周期开始标记，让系统自己的预测也更准"),
                .init(kind: .added, text: "新增「经期跟踪」页：今天的状态与倒计时、平均周期 / 平均经期、按月着色的日历、历史记录列表；可以一键「今天开始 / 今天结束」，也能补记任意日期"),
                .init(kind: .added, text: "日历页同步显示经期：经期当天实心玫红、预测日虚线环，当天列表里多一行「经期第 N 天 / 预计经期」，右上角入口直达经期页"),
                .init(kind: .fixed, text: "首次授权后还要进设置手动打开「双向同步」：现在系统弹窗一允许就自动开启并立刻同步一次。只有「从来没设置过」才自动开，主动关过的不会被强行打开")
            ]
        ),
        VersionRecord(
            version: "1.34",
            previous: "1.33",
            date: "2026-12-04",
            changes: [
                .init(kind: .fixed, text: "创建任务后菜单关闭滞后：点发送时先落库、再退场，SwiftData 的同步写入把「面板下落」那一帧整帧吞掉 —— 面板停在半空约 0.4 秒后被一刀切掉。现在先退场、0.12 秒后再落库，面板和键盘同一帧起落"),
                .init(kind: .improved, text: "退场改成单一位移 + 单一曲线：不再让「键盘高度归零」和「面板自身下移」两条动画抢同一帧；退场换成和键盘同样「先快后慢」的 easeOut，行程比键盘长，始终跑在键盘前面，收得和参考 App 一样干脆"),
                .init(kind: .improved, text: "页面底色从纯黑改成石墨 #191919（和参考一致），面板、标签栏、分割线逐级提亮，深色界面不再是一整块死黑"),
                .init(kind: .added, text: "设置 → 页面底色：石墨 / 纯黑 / 深空灰 / 夜蓝 / 松绿 / 暖褐六种可选，点一下全部页面立刻换色")
            ]
        ),
        VersionRecord(
            version: "1.33",
            previous: "1.32",
            date: "2026-12-04",
            changes: [
                .init(kind: .fixed, text: "周视图顶部被裁切：分页页面的高度和可视区不一致，整页被往上顶了约一行，第一天的「周一 / 周二」日期头和头两条任务被切掉"),
                .init(kind: .improved, text: "周视表格 4 行改为严格等分可用高度，不再被 190pt 上限卡住——大屏上最后一行不会再留空、也不会顶出屏幕"),
                .init(kind: .fixed, text: "创建任务后菜单「闪一下」：退场不再依赖状态回调同步，遮罩正常淡出、面板整块滑出屏幕，最后不再被硬切掉"),
                .init(kind: .improved, text: "去掉键盘高度「冻结」机制：打开日期面板再关掉，面板也能准确贴回键盘，不会卡在半空")
            ]
        ),
        VersionRecord(
            version: "1.32",
            previous: "1.31",
            date: "2026-12-04",
            changes: [
                .init(kind: .added, text: "「更多 → 标签」直接对接 iOS 提醒事项：菜单里列出的就是提醒事项里的 #标签，勾选后写回备注，在提醒事项里是同一个原生标签"),
                .init(kind: .improved, text: "从提醒事项同步回来的任务会读出正文里的 #标签，标签在 App 内也能看到；备注里的 # 不再重复显示成正文"),
                .init(kind: .improved, text: "周视图左右翻周改成系统原生分页：手指拖多少走多少、相邻两周一起跟手、松手按速度吸附，不再出现旧页先滑走、中间露黑边"),
                .init(kind: .fixed, text: "周视图翻周卡顿：分页时不再重建整页 8 个格子，按天分组也做了缓存，任务再多也只做一次平移"),
                .init(kind: .fixed, text: "创建任务后菜单关闭滞后：点发送后键盘先落、面板还悬在半空淡出，现在面板跟着键盘一起落下去")
            ]
        ),
        VersionRecord(
            version: "1.31",
            previous: "1.30",
            date: "2026-12-04",
            changes: [
                .init(kind: .fixed, text: "工具条图标大小不一：图片偏大、闪电偏细高、清单偏扁，现在按各符号的实际尺寸分别定字号，视觉大小统一到 20pt"),
                .init(kind: .fixed, text: "图标间距忽宽忽窄（日历到清单那段多了 5pt），现在六个图标共用同一个槽位，间距完全一致"),
                .init(kind: .improved, text: "面板弹出速度对齐键盘：自身滑入从 0.18s 提到 0.25s，并去掉聚焦前的 0.06s 延迟，面板和键盘同帧起、同帧落")
            ]
        ),
        VersionRecord(
            version: "1.30",
            previous: "1.29",
            date: "2026-12-04",
            changes: [
                .init(kind: .added, text: "只写时段也能识别：早上 07:00、中午 12:00、下午 13:00、晚上 20:00（傍晚 18:00），时段词整段高亮"),
                .init(kind: .improved, text: "时段词和日期可以组合，「明天早上」「16号下午」都会带上对应的默认时刻"),
                .init(kind: .improved, text: "没设日期时日期按钮只留日历图标，不再占位写「日期」两个字")
            ]
        ),
        VersionRecord(
            version: "1.29",
            previous: "1.28",
            date: "2026-12-04",
            changes: [
                .init(kind: .fixed, text: "输入「明天早上9点」时日期片段要再敲一个字才整体高亮，现在打完最后一个字立刻整段变色"),
                .init(kind: .improved, text: "日期摘要改成紧凑写法：今天 / 明天 / 后天，当年写「2/15 09:00」，跨年才写「2027/2/15 09:00」"),
                .init(kind: .fixed, text: "「明年2月15号早上9点」这类长日期会把工具条挤爆、末尾被省略号截掉，现在能完整显示")
            ]
        ),
        VersionRecord(
            version: "1.28",
            previous: "1.27",
            date: "2026-12-04",
            changes: [
                .init(kind: .added, text: "工具条新增清单图标（日期右侧、图片左侧），点开直接是系统「提醒事项」里的清单"),
                .init(kind: .improved, text: "每个清单前面带它在系统里的颜色圆点，选中的一项是同色对勾，工具条图标也跟着变成该清单的颜色"),
                .init(kind: .improved, text: "没有输入日期时日期保持空白，不再默认填上当前时间"),
                .init(kind: .added, text: "日期识别新增「16号」「下个月16号」「下下个月3号」「这个月20号」"),
                .init(kind: .fixed, text: "「明年2月3日」这类带年份前缀的日期能整段识别并高亮，「明年」不再留在标题里")
            ]
        ),
        VersionRecord(
            version: "1.27",
            previous: "1.26",
            date: "2026-12-03",
            changes: [
                .init(kind: .added, text: "快捷创建面板弹出时给一次轻震，和面板滑入同时发生"),
                .init(kind: .improved, text: "面板标题字号调小一号，整行更收得住"),
                .init(kind: .improved, text: "面板底部两个角顺着键盘的圆角做了过渡，不再漏出黑色直角缺口"),
                .init(kind: .fixed, text: "「每天晚上 10 点」这类重复任务识别不出来、只会被当成单次任务"),
                .init(kind: .added, text: "「更多」里新增重复选项：跟随文字 / 不重复 / 每天 / 工作日 / 每周 / 每月 / 每年"),
                .init(kind: .improved, text: "重复关键词也会和日期一样高亮，日期胶囊直接显示「每天 · 22:00」；支持每天 / 每个工作日 / 每周一三五 / 每个月的 3 号 / 每年 / 每 3 天")
            ]
        ),
        VersionRecord(
            version: "1.26",
            previous: "1.25",
            date: "2026-12-03",
            changes: [
                .init(kind: .improved, text: "创建任务窗口改为整幅宽、贴键盘的底部面板：顶部 20pt 圆角、去掉标题栏与关闭按钮"),
                .init(kind: .improved, text: "标题变成大号输入框，「明天中午 12 点」这类时间片段会以强调色 + 圆角底色实时高亮"),
                .init(kind: .improved, text: "标题下方新增「描述」副行，工具条收成一行：日期、图片、优先级、紧急、更多 + 圆形发送键"),
                .init(kind: .added, text: "点日期弹出独立面板：今天 / 明天 / 下周一 快捷项 + 图形日历 + 时间"),
                .init(kind: .improved, text: "标签、清单、星标、写入目标收进「更多」，紧急做成工具条上的一键开关"),
                .init(kind: .improved, text: "面板跟随键盘的动画时长与曲线，底边始终贴着键盘；弹出日期面板时面板不再来回跳")
            ]
        ),
        VersionRecord(
            version: "1.25",
            previous: "1.23",
            date: "2026-12-03",
            changes: [
                .init(kind: .improved, text: "批量操作栏改成和底部模块栏一致的悬浮圆角液态玻璃（iOS 26 glassEffect），不再是一条通栏"),
                .init(kind: .improved, text: "「清单」改为列出系统「提醒事项」里真实存在的清单"),
                .init(kind: .improved, text: "删除确认弹窗统一为 17pt 常规字重，标题与按钮不再加粗"),
                .init(kind: .fixed, text: "双指下滑多选时，列表会跟着一起向下滚动")
            ]
        ),
        VersionRecord(
            version: "1.23",
            previous: "1.22",
            date: "2026-12-03",
            changes: [
                .init(kind: .improved, text: "多选时自动收起底部 5 个模块栏，批量操作栏直接占用它的位置，不再上下叠两层"),
                .init(kind: .improved, text: "批量操作栏改为系统标签栏样式：全宽、毛玻璃底、图标在上文字在下"),
                .init(kind: .fixed, text: "「我的清单」在新版本里重复生成相同清单和示例任务"),
                .init(kind: .improved, text: "清单固定为工作、个人、学习三个；历史重复的同名清单会自动合并，任务不丢")
            ]
        ),
        VersionRecord(
            version: "1.22",
            previous: "1.21",
            date: "2026-12-03",
            changes: [
                .init(kind: .added, text: "任务页支持双指下滑多选：手指划过的任务会被连续选中"),
                .init(kind: .added, text: "多选后底部出现操作栏：日期与时间、移到清单、删除、更多"),
                .init(kind: .added, text: "批量完成、添加标签、旗标、标记为紧急都在「更多」里，一次作用于全部选中任务"),
                .init(kind: .improved, text: "多选态整行淡蓝高亮、圆圈变成蓝色勾选，顶部实时显示已选数量")
            ]
        ),
    ]
}
