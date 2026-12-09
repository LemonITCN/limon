// golden 用的示例：mermaid 官方文档的典型例子 + 中文例子 + 复杂流程图。
const goldenSamples = <String, String>{
  'flowchart_official': '''
flowchart TD
    A[Christmas] -->|Get money| B(Go shopping)
    B --> C{Let me think}
    C -->|One| D[Laptop]
    C -->|Two| E[iPhone]
    C -->|Three| F[fa:fa-car Car]
''',
  'flowchart_shapes_zh': '''
flowchart LR
    开始([开始]) --> 输入[/读取配置/]
    输入 --> 校验{配置有效？}
    校验 -- 是 --> 连接[(连接数据库)]
    校验 -- 否 --> 报错>记录错误并退出]
    连接 ==> 处理[[批量处理任务]]
    处理 -.-> 缓存{{写入缓存}}
    处理 --> 结束(((结束)))
    缓存 --o 结束
    报错 --x 结束
    classDef warn fill:#FDE2E2,stroke:#E5484D,color:#8A1C1F
    class 报错 warn
    style 处理 stroke-width:2px
''',
  'flowchart_subgraphs': '''
flowchart TB
    c1-->a2
    subgraph one
    a1-->a2
    end
    subgraph two
    b1-->b2
    end
    subgraph three
    c1-->c2
    end
    one --> two
    three --> two
    two --> c2
''',
  'flowchart_complex_zh': '''
---
title: 订单处理全流程
---
flowchart TD
    用户([用户下单]) --> 网关[API 网关]
    网关 --> 鉴权{已登录？}
    鉴权 -->|否| 登录[跳转登录页]
    登录 --> 鉴权
    鉴权 -->|是| 限流{超过限流？}
    限流 -->|是| 拒绝[返回 429]
    限流 -->|否| 下单服务
    subgraph 订单域
        direction TB
        下单服务[创建订单] --> 校验库存{库存充足？}
        校验库存 -->|不足| 缺货[标记缺货并通知]
        校验库存 -->|充足| 锁库存[锁定库存]
        锁库存 --> 计价[计算价格与优惠]
        计价 --> 写订单[(写入订单表)]
    end
    subgraph 支付域
        发起支付[生成支付单] --> 渠道{选择渠道}
        渠道 -->|微信| 微信支付[微信支付]
        渠道 -->|支付宝| 支付宝[支付宝]
        渠道 -->|银行卡| 银行卡[银联]
        微信支付 & 支付宝 & 银行卡 --> 回调[支付回调]
        回调 --> 验签{签名正确？}
        验签 -->|否| 告警[安全告警]
        验签 -->|是| 支付成功[更新支付状态]
    end
    写订单 --> 发起支付
    支付成功 --> 消息队列[[发送订单已支付消息]]
    subgraph 履约域
        消息队列 --> 扣库存[扣减库存]
        消息队列 --> 积分[发放积分]
        消息队列 --> 发票[开具电子发票]
        扣库存 --> 仓库{就近仓库有货？}
        仓库 -->|有| 出库[生成出库单]
        仓库 -->|无| 调拨[跨仓调拨]
        调拨 --> 出库
        出库 --> 物流[对接物流]
        物流 --> 签收([用户签收])
    end
    缺货 -.-> 用户
    告警 -.-> 运维[值班人员处理]
    签收 --> 评价[邀请评价]
    评价 --> 结束(((完成)))
    拒绝 --> 结束
''',
  'sequence_official': '''
sequenceDiagram
    Alice->>+John: Hello John, how are you?
    Alice->>+John: John, can you hear me?
    John-->>-Alice: Hi Alice, I can hear you!
    John-->>-Alice: I feel great!
    loop Every minute
        John-->>Alice: Great!
    end
    Note right of John: Rational thoughts<br/>prevail!
''',
  'sequence_zh': '''
sequenceDiagram
    autonumber
    actor 用户
    participant 前端 as App 前端
    participant 服务 as 订单服务
    participant 库 as 数据库
    用户->>前端: 点击「提交订单」
    前端->>+服务: POST /orders
    服务->>库: 查询库存
    alt 库存充足
        库-->>服务: 库存 = 12
        服务->>库: 写入订单
        服务-->>前端: 201 已创建
    else 库存不足
        库-->>服务: 库存 = 0
        服务--x前端: 409 缺货
    end
    deactivate 服务
    par 异步通知
        服务-)用户: 推送下单结果
    and
        服务-)库: 记录审计日志
    end
    前端->>前端: 刷新页面
    Note over 前端,服务: 全程 HTTPS
''',
  'class_official': '''
classDiagram
    Animal <|-- Duck
    Animal <|-- Fish
    Animal <|-- Zebra
    Animal : +int age
    Animal : +String gender
    Animal: +isMammal()
    Animal: +mate()
    class Duck{
        +String beakColor
        +swim()
        +quack()
    }
    class Fish{
        -int sizeInFeet
        -canEat()
    }
    class Zebra{
        +bool is_wild
        +run()
    }
''',
  'class_zh': '''
classDiagram
    direction LR
    class 形状 {
        <<interface>>
        +面积() double
        +周长() double
    }
    class 圆 {
        -double 半径
        +面积() double
    }
    class 矩形 {
        -double 宽
        -double 高
    }
    class 画布 {
        +List~形状~ 图形
        +添加(形状 s) void
        +绘制()\$ void
    }
    形状 <|.. 圆
    形状 <|.. 矩形
    画布 "1" o-- "*" 形状 : 包含
    画布 *-- 图层 : 组成
    画布 ..> 渲染器 : 使用
    note for 画布 "一个画布可以\\n放很多图形"
''',
  'state_official': '''
stateDiagram-v2
    [*] --> Still
    Still --> [*]
    Still --> Moving
    Moving --> Still
    Moving --> Crash
    Crash --> [*]
''',
  'state_zh': '''
stateDiagram-v2
    [*] --> 待支付
    待支付 --> 已取消 : 超时 / 用户取消
    待支付 --> 已支付 : 支付成功
    state 已支付 {
        [*] --> 备货中
        备货中 --> 已发货 : 出库
        已发货 --> 已签收 : 签收
        已签收 --> [*]
    }
    state 分流 <<choice>>
    已支付 --> 分流
    分流 --> 已完成 : 无售后
    分流 --> 售后中 : 申请退款
    state 售后中 {
        [*] --> 审核
        审核 --> 退款
        --
        [*] --> 退货物流
        退货物流 --> 入库
    }
    售后中 --> 已完成
    已完成 --> [*]
    已取消 --> [*]
    note right of 待支付 : 15 分钟未支付自动取消
''',
  'er_official': '''
erDiagram
    CUSTOMER ||--o{ ORDER : places
    ORDER ||--|{ LINE-ITEM : contains
    CUSTOMER }|..|{ DELIVERY-ADDRESS : uses
''',
  'er_zh': '''
erDiagram
    用户 ||--o{ 订单 : 下单
    订单 ||--|{ 订单明细 : 包含
    商品 ||--o{ 订单明细 : 被购买
    用户 }o--o| 会员卡 : 持有
    用户 {
        bigint id PK
        string 昵称
        string 手机号 UK "登录用"
    }
    订单 {
        bigint id PK
        bigint 用户id FK
        decimal 金额
        datetime 创建时间
    }
    订单明细 {
        bigint 订单id FK
        bigint 商品id FK
        int 数量
    }
    商品 {
        bigint id PK
        string 名称
        decimal 单价
    }
''',
  'gantt_official': '''
gantt
    title A Gantt Diagram
    dateFormat YYYY-MM-DD
    section Section
        A task          :a1, 2014-01-01, 30d
        Another task    :after a1, 20d
    section Another
        Task in Another :2014-01-12, 12d
        another task    :24d
''',
  'gantt_zh': '''
gantt
    title 版本 1.2 开发计划
    dateFormat YYYY-MM-DD
    axisFormat %m-%d
    excludes weekends
    section 设计
        需求评审        :done, des1, 2026-03-02, 3d
        交互稿          :done, des2, after des1, 4d
    section 开发
        服务端接口      :active, dev1, 2026-03-11, 8d
        客户端界面      :dev2, after des2, 10d
        联调            :crit, dev3, after dev1, 4d
    section 发布
        回归测试        :crit, test1, after dev3, 3d
        上线            :milestone, rel, after test1, 0d
''',
  'pie_official': '''
pie title Pets adopted by volunteers
    "Dogs" : 386
    "Cats" : 85
    "Rats" : 15
''',
  'pie_zh': '''
pie showData
    title 本月支出构成
    "房租" : 4200
    "餐饮" : 1860.5
    "交通" : 420
    "娱乐" : 650
    "其他" : 300
''',
  'mindmap_official': '''
mindmap
  root((mindmap))
    Origins
      Long history
      ::icon(fa fa-book)
      Popularisation
        British popular psychology author Tony Buzan
    Research
      On effectiveness<br/>and features
      On Automatic creation
        Uses
            Creative techniques
            Strategic planning
            Argument mapping
    Tools
      Pen and paper
      Mermaid
''',
  'mindmap_zh': '''
mindmap
  root((Limon))
    Worker
      远程执行命令
      截屏与操作界面
      文件浏览
    服务器
      大模型调度
      定时任务
      MCP 插件
    客户端
      六端 Flutter
      流程图引擎
      查看器
    安全
      两步验证
      证书指纹固定
''',
  'timeline_official': '''
timeline
    title History of Social Media Platform
    2002 : LinkedIn
    2004 : Facebook
         : Google
    2005 : YouTube
    2006 : Twitter
''',
  'timeline_zh': '''
timeline
    title 项目里程碑
    section 筹备
      一月 : 立项 : 组建团队
      二月 : 技术选型
    section 开发
      三月 : 服务端第一版
      四月 : 客户端六端
           : 流程图引擎
    section 发布
      五月 : 公测
''',
  'journey_official': '''
journey
    title My working day
    section Go to work
      Make tea: 5: Me
      Go upstairs: 3: Me
      Do work: 1: Me, Cat
    section Go home
      Go downstairs: 5: Me
      Sit down: 5: Me
''',
  'journey_zh': '''
journey
    title 首次使用体验
    section 安装
      下载安装包: 4: 用户
      首次启动: 3: 用户
    section 登录
      输入服务器地址: 2: 用户, 管理员
      两步验证: 3: 用户
    section 使用
      第一次对话: 5: 用户
''',
  'quadrant_official': '''
quadrantChart
    title Reach and engagement of campaigns
    x-axis Low Reach --> High Reach
    y-axis Low Engagement --> High Engagement
    quadrant-1 We should expand
    quadrant-2 Need to promote
    quadrant-3 Re-evaluate
    quadrant-4 May be improved
    Campaign A: [0.3, 0.6]
    Campaign B: [0.45, 0.23]
    Campaign C: [0.57, 0.69]
    Campaign D: [0.78, 0.34]
    Campaign E: [0.40, 0.34]
    Campaign F: [0.35, 0.78]
''',
  'quadrant_zh': '''
quadrantChart
    title 需求优先级
    x-axis 投入小 --> 投入大
    y-axis 价值低 --> 价值高
    quadrant-1 规划进版本
    quadrant-2 马上做
    quadrant-3 有空再说
    quadrant-4 暂不考虑
    流程图引擎: [0.75, 0.85]
    深色模式: [0.2, 0.7]
    导出 PDF: [0.55, 0.35]
    快捷键: [0.15, 0.3]
''',
  'gitgraph_official': '''
gitGraph
    commit
    commit
    branch develop
    checkout develop
    commit
    commit
    checkout main
    merge develop
    commit
    commit
''',
  'gitgraph_zh': '''
gitGraph
    commit id: "初始化"
    branch 开发
    checkout 开发
    commit id: "登录页"
    branch 功能-流程图
    commit id: "解析器"
    commit id: "布局" type: HIGHLIGHT
    checkout 开发
    merge 功能-流程图
    checkout main
    commit id: "修复崩溃" tag: "v1.0.1"
    merge 开发 tag: "v1.1.0"
''',
  'theme_forest': '''
%%{init: {'theme': 'forest'}}%%
flowchart LR
    A[森林主题] --> B{判断}
    B -->|是| C[继续]
    B -->|否| D[停止]
''',
};
