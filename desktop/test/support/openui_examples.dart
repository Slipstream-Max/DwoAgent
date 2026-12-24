enum OpenUiExample {
  performance('推理性能', r'''
root = Stack([model, stats, plot, results])
$precision = "FP4"
model = Select("Qwen3-8B", "precision", $precision, ["FP4", "FP8", "FP16"], "单卡推理 · 示例数据")
is4 = $precision == "FP4"
is8 = $precision == "FP8"
speed = is4 ? [84, 148, 217, 268, 302, 339, 352, 347, 366] : is8 ? [65, 107, 152, 196, 210, 239, 267, 263, 275] : [38, 62, 91, 117, 124, 143, 155, 154, 162]
stats = Grid([peak, first, memory])
peak = Metric("峰值吞吐", @Max(speed), "tok/s", "gauge")
first = Metric("首字延迟", is4 ? 92 : is8 ? 118 : 174, "ms", "timer")
memory = Metric("显存占用", is4 ? 5.6 : is8 ? 9.8 : 17.2, "GB", "memory")
plot = Panel([line])
line = LineChart("并发吞吐量", "并发数", "tok/s", [1, 2, 4, 6, 8, 10, 12, 14, 16], speed)
results = Panel([title, table])
title = Heading("精度对比")
table = Table(["精度", "吞吐 (tok/s)", "首字 (ms)", "显存 (GB)"], [["FP4", 366, 92, 5.6], ["FP8", 275, 118, 9.8], ["FP16", 162, 174, 17.2]], $precision, "precision")
'''),
  parameters('实验参数', r'''
root = Stack([intro, config, estimate, submit])
intro = Heading("推理实验", "调整参数查看预估结果。仅使用示例数据，不会运行任务。")
$precision = "FP8"
$concurrency = 4
$warmup = true
config = Panel([mode, workers, warm])
mode = Select("量化精度", "precision", $precision, ["FP4", "FP8", "FP16"])
workers = Stepper("并发数", "concurrency", $concurrency, 1, 16)
warm = Switch("预热模型", "warmup", $warmup)
estimate = Grid([requests, memory])
requests = Metric("总请求数", $concurrency * 10 + ($warmup ? 2 : 0), "次", "gauge")
memory = Metric("预估显存", @Round(($precision == "FP4" ? 5 : $precision == "FP8" ? 9 : 17) + $concurrency * 0.2, 1), "GB", "memory")
submit = Button("确认参数", @ToAssistant("experiment"))
'''),
  survey('需求确认', r'''
root = Stack([intro, form, submit])
intro = Heading("选择测试方案", "仅在当前预览中查看提交结果，不会发给模型。")
$goal = ""
$target = "Windows ARM64"
$report = true
$note = ""
form = Panel([goal, target, report, note])
goal = RadioGroup("优先优化哪一项？", "goal", $goal, ["降低首字延迟", "提高并发吞吐量", "减少显存占用"])
target = Select("测试平台", "target", $target, ["Windows ARM64", "Windows x64", "macOS"])
report = Switch("附上对比报告", "report", $report)
note = Input("补充说明", "note", $note, "选填")
submit = Button("提交答案", @ToAssistant("survey"))
''');

  const OpenUiExample(this.title, this.source);
  final String title;
  final String source;
}
