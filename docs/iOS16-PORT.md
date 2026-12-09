# 降到 iOS 16.0 的移植说明

原项目最低支持 iOS 17.0，唯一无法绕开的硬门槛是 **SwiftData**（iOS 17 才引入的数据框架）。
本分支把数据层整体换成「JSON 文件 + 内存数组」，部署目标下调到 **iOS 16.0**，其余阅读器、排版、
在线书源、仿真翻页等逻辑保持原样。

## 一、为什么不能只改版本号

| 依赖 | 位置 | 是否 iOS 17 专属 |
| --- | --- | --- |
| `import SwiftData` / `@Model` / `@Query` / `ModelContext` / `#Predicate` / `FetchDescriptor` | 31 个文件 | 是，必须替换 |
| `ContentUnavailableView` | 1 处 | 是（iOS 17），已替换为等价 `VStack` |
| `.onChange(of:) { old, new in }` 双参数闭包 | 33 处 | 是（iOS 17 形式），已改为单参数 |
| `.presentationBackground(_:)` | 10 处 | iOS 16.4+，已用 `#available` 兼容层兜底 |
| SwiftUI `NavigationStack` / `TabView` / TextKit 2 / `UIPageViewController.pageCurl` | 大量 | 否（iOS 15/16 可用），未改动 |
| `Readers/Glass` 的 `UIVisualEffectView` + `UIBlurEffect` | 阅读页毛玻璃 | 否，未改动 |

## 二、数据层改造

新增 `SwiftRead/Services/AppStore.swift`，替代 `PersistenceController`（已删除）：

- 5 个实体（`Book` / `ReadingProgress` / `Bookmark` / `Highlight` / `ReplacementRule`）由
  `@Model` 改为普通 `final class ... : Identifiable, Codable`，属性与构造器保持不变。
- 数据以 5 个 JSON 文件存放在 `Application Support/Data/`：`Books.json`、`Progresses.json`、
  `Bookmarks.json`、`Highlights.json`、`Rules.json`。
- `AppStore` 内部用 `NSRecursiveLock` 保护读写，任意线程可调用；变更通知派发到主线程。
- 写入做了 0.35 秒合并节流（阅读翻页会高频保存进度），进入后台/退出时立即落盘。
- 写入文件损坏时自动备份为 `*.corrupt-<时间戳>`，不会静默覆盖。

接口映射：

| 原 SwiftData | 现在 |
| --- | --- |
| `context.insert(x)` | `store.insert(x)` / `AppStore.shared.insert(x)` |
| `context.delete(x)` | `store.delete(x)` |
| `try context.save()` | `store.save()`（不再抛错） |
| `context.fetch(FetchDescriptor<T>(predicate: #Predicate { ... }))` | `store.xxx(where: { ... })` |
| `@Query(...) var books` | 计算属性 `store.books` / `store.booksByRecentlyAdded` 等 |
| `context.rollback()` | 移除（JSON 写入不失败，原回滚分支一并删除） |

视图侧用 `@ObservedObject private var store = AppStore.shared` 订阅刷新；
`BooksView`、`LibraryView`、`SettingsView`、`ReplacementRulesView`、`ReplacementRuleEditorView` 五处保留该属性，
其余只做一次性读写的视图直接调用 `AppStore.shared`，避免与已有的书源 `store` 属性重名。

## 三、兼容层

`SwiftRead/Utilities/ViewCompatibility.swift`：

```swift
extension View {
    @ViewBuilder
    func presentationBackgroundCompat<S: ShapeStyle>(_ style: S) -> some View {
        if #available(iOS 16.4, *) {
            self.presentationBackground(style)
        } else {
            self.background(style)
        }
    }
}
```

iOS 16.0 ~ 16.3 上弹层的背景材质会退化为普通背景，圆角与外阴影由系统默认值接管，功能不受影响。

## 四、已知限制

1. **旧数据不迁移**：原来 SwiftData 的 `default.store` 无法在 iOS 16 运行时读取，覆盖安装后书架是空的；
   书籍文件仍在沙盒 `Documents/Library` 里，重新导入即可被去重识别（按内容哈希）。
2. **16.0 ~ 16.3 的弹层背景**：见上，视觉差异，不影响功能。
3. **未在真机验证**：改造在 Windows 上完成，没有 Xcode 环境，第一轮 Actions 构建可能需要按日志修少量编译错误
   （最可能是 Codable 合成或签名不匹配一类的机械问题）。
4. 原项目 `AGENTS.md`/`README.md` 中的 iOS 17 描述已同步更新。

## 五、出包流程

1. Fork 或新建仓库，把本分支代码推上去。
2. 仓库自带 `.github/workflows/release.yml`，推 `v*` tag 即在 `macos-latest` 上编译未签名 IPA：

```bash
git tag v1.0.9-ios16
git push origin v1.0.9-ios16
```

3. Actions 页面下载 `Lereader-1.0.9-ios16-unsigned.ipa`（也可手动 `workflow_dispatch` 只取产物）。
4. 用 AltStore / Sideloadly / TrollStore 自签后安装。

## 六、构建注意

- 工程文件为 Xcode 16 格式（`objectVersion = 77`），需要 Xcode 16 及以上（`macos-latest` 满足）。
- `IPHONEOS_DEPLOYMENT_TARGET = 16.0` 已改（工程两处 configuration）。
- 若第一轮编译报错，优先看 `xcodebuild` 输出的第一条 error，常见为：
  - 某个 `store.` 属性在文件内不存在（说明该视图删了属性但仍有引用）；
  - Codable 合成失败（给对应类补 `CodingKeys` 或手写 `init(from:)`）。
