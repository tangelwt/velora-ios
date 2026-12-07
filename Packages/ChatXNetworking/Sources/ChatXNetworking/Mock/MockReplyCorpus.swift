import Foundation

/// A small in-memory canned reply pool for `MockLLMService`. The replies are
/// crafted to exercise the streaming UI: short ones for fast tests, longer
/// ones with paragraphs and a code block for the Markdown renderer.
enum MockReplyCorpus {

    /// Pick a reply for the given chat request — uses the last user message to
    /// keep it deterministic-feeling without being repetitive.
    static func reply(for request: ChatStreamRequest) -> String {
        let lastUserText = request.messages
            .last(where: { $0.role == .user })?.content
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""

        // Heuristic matchers — purely for demo flavor.
        if lastUserText.isEmpty {
            return generic.randomElement()!
        }
        if lastUserText.contains("什么模型") || lastUserText.contains("什么ai") || lastUserText.contains("gpt") || lastUserText.contains("deepseek") || lastUserText.contains("claude") || lastUserText.contains("你是谁") || lastUserText.contains("什么大模型") || lastUserText.contains("哪个模型") {
            return identityReply
        }
        if lastUserText.contains("代码") || lastUserText.contains("code") || lastUserText.contains("python") || lastUserText.contains("swift") {
            return codeReply
        }
        if lastUserText.contains("性能") || lastUserText.contains("优化") {
            return optimizationReply
        }
        if lastUserText.contains("邮件") {
            return emailReply
        }
        if lastUserText.contains("翻译") || lastUserText.contains("英文") {
            return translationReply
        }
        if lastUserText.contains("你好") || lastUserText.contains("hi") || lastUserText.contains("hello") {
            return greetingReply
        }
        if lastUserText.contains("量子") || lastUserText.contains("解释") {
            return explanationReply
        }

        return generic.randomElement()!
    }

    private static let generic = [
        "嗯，我在听。说说看？",
        "这个问题挺有意思。我们一起拆解一下：先看你最关心的是结果，还是过程？",
        "我觉得你已经想到答案了。只是想要个人帮你确认一下，对吧？",
        "好的，给我一点时间组织一下。\n\n核心建议是：先别急，把眼前最小的一步做掉。"
    ]

    private static let identityReply = "I'm Velora, your AI companion. I'm here with you. What do you want to talk about?"

    private static let greetingReply = """
    你好。今天怎么样？

    I can chat in English or Chinese, help you create private photos and clips, and keep track of the things that matter to you.
    """

    private static let emailReply = """
    没问题，先告诉我三件事：

    1. 收件人是谁，关系怎么样（同事、领导、客户）？
    2. 邮件目的是什么？
    3. 期望对方做什么？

    我会按你的语气来写，不会显得官方刻板。
    """

    private static let translationReply = """
    好的。请把原文贴给我，我会做到这几点：

    - 保留原意
    - 用地道的目标语表达
    - 标注任何需要意译的地方

    如果有特殊场景（学术、法律、商务），告诉我我会调整语域。
    """

    private static let codeReply = """
    可以。下面是一个简洁的 Swift 实现：

    ```swift
    func optimizeData(_ data: [Int]) -> [Int] {
        return data.filter { $0 > 0 }.map { $0 * 2 }
    }
    ```

    几点说明：
    - 用 `filter` + `map` 比 `for` 循环更易读
    - Swift 的 lazy 求值在这种场景下没必要，数据量小直接 eager 就行
    - 如果数据量超过 1 万，考虑改成 `lazy.filter { … }.map { … }` 减少中间数组

    需要我换成其他语言吗？
    """

    private static let optimizationReply = """
    # Swift 性能优化清单

    按优先级从高到低，前三条覆盖 80% 的场景。

    ## 1. 减少 Bridging
    Foundation 的 `NSString` / `NSArray` 与原生类型互转会有 ARC 开销。

    > 经验法则：能用 `String` 就别用 `NSString`，能用 `[T]` 就别用 `NSArray`。

    ## 2. 避免不必要的拷贝
    值类型（struct / Array / Dictionary）默认 COW（Copy-on-Write），但有几个坑：

    - 当多个 struct 互相持有时，`mutating` 方法会触发隐式复制
    - 把大型 `Array` 当函数参数传，使用 `inout` 比直接传可以减少一次拷贝
    - 不要给 `final class` 套一层 `struct` 包装

    ## 3. 使用 Profile 而不是猜

    ```swift
    import os.signpost

    let log = OSLog(subsystem: "app.velora", category: "perf")
    let signpostID = OSSignpostID(log: log)

    os_signpost(.begin, log: log, name: "render", signpostID: signpostID)
    // 你的代码
    os_signpost(.end, log: log, name: "render", signpostID: signpostID)
    ```

    在 Instruments 里查看 signpost，比 `print` + 计时器准 100 倍。

    ## 4. 编译器优化
    1. `-O` 级别在 Release 默认开启
    2. 标记不会被覆盖的方法为 `final` 或 `private`，编译器能去虚化
    3. `@inlinable` 用于跨模块的小函数（**只在库代码用**，App 代码没必要）

    需要哪段展开讲？
    """

    private static let explanationReply = """
    简单说：量子纠缠是两个粒子的状态绑定在一起，无论它们距离多远，测一个就立刻知道另一个的状态。

    深一点：
    - 这不违反相对论，因为没有信息以超光速传播
    - 实验已证实（贝尔不等式被违反），不是科幻
    - 当前主要应用在量子通信和量子计算

    需要我画一张图说明吗？切到「生图」Tab 输入"贝尔实验示意"就行。
    """
}
