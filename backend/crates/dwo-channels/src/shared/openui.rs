//! Plain chat projection for transports without a Dwo renderer. Only read
//! literals and named references. Never execute expressions, actions or tools.
use serde_json::Value;
use std::{borrow::Cow, collections::HashMap};

const FALLBACK: &str = "交互视图请在 DwoAgent 中查看，也可以直接回复你的需求。";

fn raw_root(s: &str) -> bool {
    s.trim_start()
        .strip_prefix("root")
        .and_then(|r| r.trim_start().strip_prefix('='))
        .and_then(|r| {
            let tail = r.trim_start();
            ["Stack", "Dashboard", "Col"]
                .iter()
                .find_map(|name| tail.strip_prefix(name))
        })
        .is_some_and(|r| r.trim_start().starts_with('('))
}

fn is_ui(lang: &str) -> bool {
    ["openui", "openui-lang"]
        .iter()
        .any(|name| lang.eq_ignore_ascii_case(name))
}

fn fence(line: &str) -> Option<(&str, &str)> {
    let line = line.trim_end();
    let body = line.trim_start_matches(' ');
    if line.len() - body.len() > 3 {
        return None;
    }
    let mark = body.chars().next()?;
    if !matches!(mark, '`' | '~') {
        return None;
    }
    let n = body.bytes().take_while(|&b| b == mark as u8).count();
    (n >= 3).then(|| (&body[..n], body[n..].trim()))
}

// Live QQ streams append irreversible chunks. Hold a possible opening fence
// and all following text until we have the authoritative complete response.
pub(crate) fn stream_prefix(text: &str) -> &str {
    let head = text.trim_start();
    if raw_root(head)
        || (!head.contains('\n') && head.starts_with('r') && {
            let prefix = head.split_whitespace().collect::<String>();
            ["root=Stack(", "root=Col(", "root=Dashboard("]
                .iter()
                .any(|s| s.starts_with(&prefix))
        })
    {
        return "";
    }
    let mut at = 0;
    for line in text.split_inclusive('\n') {
        let current = line.trim_start();
        if current.starts_with(['~', '`']) {
            if let Some((_, info)) = fence(line) {
                if is_ui(info)
                    || (!line.ends_with('\n')
                        && "openui-lang".starts_with(&info.to_ascii_lowercase()))
                {
                    return &text[..at];
                }
            } else if !line.ends_with('\n') && current.len() < 3 {
                return &text[..at];
            }
        }
        at += line.len();
    }
    text
}

pub(crate) fn render(text: &str) -> Cow<'_, str> {
    if raw_root(text) {
        return Cow::Owned(project(text));
    }
    if !text
        .as_bytes()
        .windows(6)
        .any(|s| s.eq_ignore_ascii_case(b"openui"))
    {
        return Cow::Borrowed(text);
    }
    let mut out = String::new();
    let (mut cursor, mut offset) = (0, 0);
    let mut opened: Option<(&str, bool)> = None;
    let mut body = 0;
    for line in text.split_inclusive('\n') {
        let end = offset + line.len();
        if let Some((marker, lang)) = fence(line) {
            if let Some((start, ui)) = opened {
                if marker.starts_with(start) && lang.is_empty() {
                    if ui {
                        out.push_str(&project(&text[body..offset]));
                        if line.ends_with('\n') {
                            out.push('\n');
                        }
                        cursor = end;
                    }
                    opened = None;
                }
            } else {
                let ui = is_ui(lang);
                if ui {
                    out.push_str(&text[cursor..offset]);
                    body = end;
                }
                opened = Some((marker, ui));
            }
        }
        offset = end;
    }
    if matches!(opened, Some((_, true))) {
        out.push_str(FALLBACK);
    } else if cursor == 0 {
        return Cow::Borrowed(text);
    } else {
        out.push_str(&text[cursor..]);
    }
    Cow::Owned(out)
}

// Split only top-level arguments, including nested arrays and escaped quotes.
fn split(s: &str) -> Vec<&str> {
    split_at(s, ',')
}
fn split_at(s: &str, delimiter: char) -> Vec<&str> {
    let (mut start, mut depth, mut quote, mut escaped) = (0, 0_usize, false, false);
    let mut args = Vec::new();
    for (i, ch) in s.char_indices() {
        if escaped {
            escaped = false;
            continue;
        }
        if quote && ch == '\\' {
            escaped = true;
            continue;
        }
        if ch == '"' {
            quote = !quote;
            continue;
        }
        if quote {
            continue;
        }
        match ch {
            '[' | '(' | '{' => depth += 1,
            ']' | ')' | '}' => depth = depth.saturating_sub(1),
            c if c == delimiter && depth == 0 => {
                args.push(s[start..i].trim());
                start = i + 1;
            }
            _ => {}
        }
    }
    if start < s.len() {
        args.push(s[start..].trim());
    }
    args
}

fn label(v: &Value) -> String {
    match v {
        Value::String(s) => s.clone(),
        Value::Number(n) => n.to_string(),
        Value::Bool(true) => "开".into(),
        Value::Bool(false) => "关".into(),
        _ => String::new(),
    }
}

struct Projection<'a> {
    refs: HashMap<&'a str, &'a str>,
    family: &'a str,
    lines: Vec<String>,
    fields: usize,
    nodes: usize,
    omitted: bool,
}

fn project(src: &str) -> String {
    if src.len() > 65536 {
        return FALLBACK.into();
    }
    let refs = split_at(src, '\n')
        .into_iter()
        .filter_map(|l| {
            let (key, expr) = l.split_once('=')?;
            Some((key.trim(), expr.trim()))
        })
        .collect();
    let mut view = Projection {
        refs,
        family: "",
        lines: vec![],
        fields: 0,
        nodes: 0,
        omitted: false,
    };
    view.family = view.call("root").map(|(name, _)| name).unwrap_or_default();
    view.visit("root", 0);
    if view.lines.is_empty() {
        return FALLBACK.into();
    }
    if view.omitted {
        view.lines.push("动态内容可在 DwoAgent 中查看。".into());
    }
    if view.fields > 0 {
        view.lines
            .push("直接回复即可，可以写题号和选项，也可以用自己的话回答。".into());
    }
    view.lines.join("\n")
}

impl<'a> Projection<'a> {
    fn resolve(&self, mut expr: &'a str) -> &'a str {
        for _ in 0..12 {
            let Some(&next) = self.refs.get(expr) else {
                return expr;
            };
            expr = next;
        }
        ""
    }
    fn items(&self, expr: &'a str) -> Vec<&'a str> {
        let list = self.resolve(expr);
        split(
            list.strip_prefix('[')
                .and_then(|s| s.strip_suffix(']'))
                .unwrap_or(list),
        )
    }
    fn call(&self, expr: &'a str) -> Option<(&'a str, Vec<&'a str>)> {
        let (name, body) = self.resolve(expr).strip_suffix(')')?.split_once('(')?;
        Some((name.trim(), split(body)))
    }
    fn choices(&self, expr: &'a str) -> String {
        let Some((kind, args)) = self.call(expr) else {
            return String::new();
        };
        let arg = |i: usize| args.get(i).copied().unwrap_or("");
        let at = match kind {
            "TextArea" | "Input" => {
                return if arg(2) == r#""password""# {
                    String::new()
                } else {
                    serde_json::from_str(self.resolve(arg(1))).unwrap_or_default()
                };
            }
            "Slider" => {
                return format!(
                    "{}–{}",
                    arg(2).parse::<f64>().unwrap_or_default(),
                    arg(3).parse::<f64>().unwrap_or(100.0)
                );
            }
            "DatePicker" => {
                return if arg(1) == r#""range""# {
                    "开始日期 / 结束日期"
                } else {
                    "日期"
                }
                .into();
            }
            "Select" | "RadioGroup" | "CheckBoxGroup" | "SwitchGroup" => 1,
            "Chips" | "OptionCards" => 2,
            _ => return String::new(),
        };
        self.items(arg(at))
            .into_iter()
            .take(20)
            .filter_map(|item| {
                let (name, params) = self.call(item)?;
                let index = match name {
                    "SelectItem" | "ChipItem" | "OptionCard" => 1,
                    "SwitchItem" | "RadioItem" | "CheckBoxItem" => 0,
                    _ => return None,
                };
                serde_json::from_str::<String>(self.resolve(params.get(index)?)).ok()
            })
            .collect::<Vec<_>>()
            .join(" / ")
    }
    // Intelligent UI choices are literals or {label,value} records. Never
    // evaluate an expression or show a serialized handler to a text channel.
    fn option_text(&self, expr: &'a str) -> String {
        self.items(expr)
            .into_iter()
            .take(20)
            .filter_map(|item| {
                let raw = self.resolve(item);
                if let Ok(Value::String(s)) = serde_json::from_str(raw) {
                    return Some(s);
                }
                let fields = split(raw.strip_prefix('{')?.strip_suffix('}')?);
                for key in ["label", "value"] {
                    for f in &fields {
                        if let Some((k, v)) = f.split_once(':')
                            && k.trim().trim_matches('"') == key
                            && let Ok(Value::String(s)) =
                                serde_json::from_str(self.resolve(v.trim()))
                        {
                            return Some(s);
                        }
                    }
                }
                None
            })
            .collect::<Vec<_>>()
            .join(" / ")
    }
    fn question(&mut self, title: &str, choices: &str) {
        self.fields += 1;
        let hint = if choices.is_empty() {
            String::new()
        } else {
            format!("（{choices}）")
        };
        self.lines.push(format!("{}. {title}{hint}", self.fields));
    }
    fn columns(&self, expr: &'a str) -> Option<(Vec<Value>, Vec<Value>)> {
        let mut headers = Vec::new();
        let mut rows: Vec<Vec<Value>> = Vec::new();
        for column in self.items(expr) {
            let ("Col" | "Column", args) = self.call(column)? else {
                return None;
            };
            if headers.len() >= 12 {
                return None;
            }
            let header = serde_json::from_str::<String>(self.resolve(args.first()?)).ok()?;
            let data: Vec<Value> = serde_json::from_str(self.resolve(args.get(1)?)).ok()?;
            if headers.is_empty() {
                rows.resize_with(data.len().min(201), Vec::new);
            }
            if rows.len() != data.len().min(201) {
                return None;
            }
            headers.push(Value::String(header));
            for (row, cell) in rows.iter_mut().zip(data) {
                row.push(cell);
            }
        }
        Some((headers, rows.into_iter().map(Value::Array).collect()))
    }
    fn visit(&mut self, expr: &'a str, depth: usize) {
        if depth > 12 || self.nodes >= 200 || self.lines.len() > 300 {
            self.omitted = true;
            return;
        }
        self.nodes += 1;
        let expr = self.resolve(expr);
        let Some((kind, body)) = expr.strip_suffix(')').and_then(|s| s.split_once('(')) else {
            self.omitted = true;
            return;
        };
        let args = split(body);
        let arg = |index: usize| args.get(index).copied().unwrap_or("");
        let literal = |index: usize| {
            serde_json::from_str::<Value>(self.resolve(arg(index))).unwrap_or_default()
        };
        let text = |i| label(&literal(i));
        let title = text(0);
        let intelligent = self.family == "Col";
        let dashboard = self.family == "Dashboard";
        match kind.trim() {
            "Title" | "Caption" | "Badge" | "Markdown" | "Quote" | "Text" | "Link"
                if intelligent =>
            {
                if title.is_empty() {
                    self.omitted = true;
                } else {
                    self.lines.push(title);
                }
            }
            "Kpi" | "KeyValue" | "Goal" | "Stat" if dashboard => {
                let (name, value, format) = if kind.trim() == "Stat" {
                    (text(4), text(0), text(1))
                } else {
                    (
                        title,
                        text(1),
                        text(if kind.trim() == "Goal" { 3 } else { 2 }),
                    )
                };
                if value.is_empty() {
                    self.omitted = true;
                } else {
                    let unit = match format.as_str() {
                        "percent" => "%",
                        "ms" => " ms",
                        "days" => " 天",
                        _ => "",
                    };
                    self.lines
                        .push(format!("{name}  {value}{unit}").trim().to_owned());
                }
            }
            "Select" | "RadioGroup" | "SegmentedControl" | "Checkbox" | "Input" | "TextArea"
            | "DatePicker" | "Slider"
                if intelligent =>
            {
                let (question, options) = match kind.trim() {
                    "Slider" => (text(4), format!("{}–{} {}", text(1), text(2), text(5))),
                    "Select" | "RadioGroup" => (text(2), self.option_text(arg(1))),
                    "SegmentedControl" => (text(4), self.option_text(arg(1))),
                    "Checkbox" => (text(1), "是 / 否".into()),
                    "Input" if text(2) == "password" => {
                        self.omitted = true;
                        return;
                    }
                    "Input" => (text(1), text(3)),
                    "TextArea" => (text(1), text(2)),
                    _ => (text(1), "日期".into()),
                };
                if !question.is_empty() || !options.is_empty() {
                    self.question(&question, options.trim());
                }
            }
            "FilterBar" | "PeriodPicker" | "SelectFilter" | "MultiSelectFilter"
            | "DateRangeFilter" | "SearchFilter" | "ChipFilter" | "CompareToggle" | "Divider"
            | "Spacer" | "Icon" | "Celebration" => {}
            "Dashboard" | "Section" | "Kpis" | "KeyValues" | "Row" | "Col" | "Box" | "List"
            | "Stack" | "Grid" | "Panel" | "Card" | "Tabs" | "Accordion" | "Steps" | "Carousel"
            | "ListBlock" | "Form" | "TabItem" | "AccordionItem" => {
                let at = match kind.trim() {
                    "Stack" if !matches!(text(1).as_str(), "" | "row" | "column") => {
                        self.lines.push(text(1));
                        0
                    }
                    "TabItem" | "AccordionItem" => {
                        self.lines.push(text(1));
                        2
                    }
                    "Section" | "Card" if dashboard => {
                        if !title.is_empty() {
                            self.lines.push(title);
                        }
                        1
                    }
                    "Form" if intelligent => usize::from(!title.is_empty()),
                    "Form" => 2,
                    _ => 0,
                };
                for child in self.items(arg(at)) {
                    if self.nodes >= 200 {
                        self.omitted = true;
                        break;
                    }
                    if kind.trim() == "List"
                        && let Ok(Value::String(item)) = serde_json::from_str(self.resolve(child))
                    {
                        self.lines.push(item);
                    } else {
                        self.visit(child, depth + 1);
                    }
                }
            }
            "TextContent" | "Label" | "MarkDownRenderer" | "Text" | "BoldText" | "TextCallout"
            | "Callout" => {
                let simple = matches!(kind.trim(), "TextContent" | "Label" | "MarkDownRenderer");
                let t = if simple { title } else { text(1) };
                let subtitle = text(2);
                if t.is_empty() {
                    self.omitted = true;
                } else {
                    self.lines.push(t);
                }
                if !simple && !subtitle.is_empty() {
                    self.lines.push(subtitle);
                }
            }
            "MetricIndicatorInline" | "MetricIndicatorWithStrikethrough" => {
                if title.is_empty() {
                    self.omitted = true;
                } else {
                    self.lines.push(format!("{} {title}", text(1)));
                }
            }
            "Heading" | "CardHeader" | "InlineHeader" | "ListItem" | "StepsItem" => {
                for s in [title, text(1)] {
                    if !s.is_empty() && self.lines.last() != Some(&s) {
                        self.lines.push(s);
                    }
                }
            }
            "Metric" => {
                let value = text(1);
                if value.is_empty() {
                    self.omitted = true;
                } else {
                    self.lines.push(format!("{title}  {value} {}", text(2)));
                }
            }
            "Table" => {
                let (headers, rows) = match (literal(0), literal(1)) {
                    (Value::Array(h), Value::Array(r)) => (h, r),
                    _ => match self.columns(arg(0)) {
                        Some(table) => table,
                        None => {
                            self.omitted = true;
                            return;
                        }
                    },
                };
                if headers.is_empty() || headers.len() > 12 {
                    self.omitted = true;
                    return;
                }
                for row in rows {
                    let Value::Array(cells) = row else {
                        self.omitted = true;
                        continue;
                    };
                    if cells.len() != headers.len() {
                        self.omitted = true;
                        continue;
                    }
                    let line = headers
                        .iter()
                        .zip(&cells)
                        .map(|(h, v)| format!("{} {}", label(h), label(v)))
                        .collect::<Vec<_>>()
                        .join(" · ");
                    self.lines.push(line);
                    if self.lines.len() >= 200 {
                        self.omitted = true;
                        break;
                    }
                }
            }
            "LineChart" => {
                let (Value::Array(x), Value::Array(y)) = (literal(3), literal(4)) else {
                    self.omitted = true;
                    return;
                };
                if x.len() != y.len() || x.is_empty() {
                    self.omitted = true;
                    return;
                }
                let axis = text(1);
                let unit = text(2);
                let points = x
                    .iter()
                    .zip(y.iter())
                    .take(12)
                    .map(|(a, b)| format!("{} → {}", label(a), label(b)))
                    .collect::<Vec<_>>()
                    .join("，");
                self.lines
                    .push(format!("{title}（{axis} → {unit}）\n{points}"));
                self.omitted |= x.len() > 12;
            }
            "FormControl" => {
                if self.call(arg(1)).is_some_and(|(name, args)| {
                    name == "Input" && args.get(2) == Some(&r#""password""#)
                }) {
                    self.omitted = true;
                    return;
                }
                self.question(&title, &self.choices(arg(1)));
            }
            "Input" | "Switch" | "Select" | "RadioGroup" | "Stepper" | "SwitchGroup"
            | "CheckBoxGroup" | "Slider" | "DatePicker" | "Chips" | "OptionCards" | "TextArea" => {
                let choices = match kind.trim() {
                    "Input" if text(2) == "password" => {
                        self.omitted = true;
                        return;
                    }
                    "Input" if !text(3).is_empty() => text(3),
                    "Switch" => "开 / 关".into(),
                    "Stepper" => format!("{}–{}", text(3), text(4)),
                    _ => literal(3)
                        .as_array()
                        .map(|items| items.iter().map(label).collect::<Vec<_>>().join(" / "))
                        .unwrap_or_else(|| self.choices(expr)),
                };
                self.question(&title, &choices);
            }
            "Notice" if literal(1) == Value::Bool(true) => self.lines.push(title),
            "Button"
                if intelligent && !arg(1).is_empty() && !arg(1).starts_with("@ToAssistant(") =>
            {
                self.omitted = true
            }
            "Button" if arg(1).starts_with("@Run(") || arg(1).starts_with("@OpenUrl(") => {
                self.omitted = true
            }
            "Button" if self.fields == 0 => {
                self.lines.push(title);
                self.fields = 1;
            }
            "Button" | "Notice" => {}
            _ => self.omitted = true,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn openui_kits_hide_source_and_project_literal_answers() {
        let lesson = r#"root = Col([Title("选择测试"),form,HtmlView("<script>hidden()</script>")])
form = Form("test",[RadioGroup($v,[{value:"a", label:"室外"}, "室内"],"环境"),Checkbox($agree,"同意"),Button("提交",@ToAssistant("ok"))])
$v="a"
$agree=false"#;
        let text = render(lesson);
        assert!(
            text.contains("选择测试")
                && text.contains("1. 环境（室外 / 室内）")
                && text.contains("2. 同意（是 / 否）")
        );
        assert!(!text.contains("script") && !text.contains("ToAssistant"));
        let body = r#"root=Dashboard([Section("本轮",[Kpis([Kpi("完成率",80,"percent")]),Row([Card("任务",[Table([Column("项目",["甲","乙"]),Column("数量",[1,2])])])])])])"#;
        let text = render(&format!("结果\n~~~openui\n{body}\n~~~\n")).into_owned();
        assert!(
            text.contains("完成率  80%") && text.contains("项目 甲") && text.contains("数量 2"),
            "{text}"
        );
        for src in [lesson, body] {
            for (i, _) in src.char_indices() {
                assert!(stream_prefix(&src[..i]).is_empty());
            }
        }
        assert_eq!(render("root = Column(123)"), "root = Column(123)");
    }
    const FORM: &str = r#"root = Stack([heading,table,panel,send], "深圳行程")
heading = Heading("行程安排")
table = Table(["日期", "地点"], [["周六","亲子园"], ["周日","博物馆"]])
panel = Panel([date, rain, transport])
date = Input("出行日期", "tripdate", $tripDate, "如 01-20 至 01-23")
rain = Switch("雨天备选","rain",$rain)
transport = RadioGroup("交通方式","type",$kind,["地铁","公交"])
send = Button("精修行程",@ToAssistant("submit"))"#;

    #[test]
    fn both_fence_styles_and_raw_output_work() {
        for (fence, language) in [("~~~", "openui"), ("```", "openui"), ("~~~", "openui-lang")] {
            let source = format!("前言\n{fence}{language}\n{FORM}\n{fence}\n后记");
            let out = render(&source);
            for s in [
                "前言",
                "日期 周六 · 地点 亲子园",
                "日期 周日 · 地点 博物馆",
                "1. 出行日期",
                "2. 雨天备选",
                "3. 交通方式",
                "地铁 / 公交",
                "直接回复",
                "后记",
            ] {
                assert!(out.contains(s), "{out}");
            }
            assert!(!out.contains("Stack("));
            assert!(!out.contains("ToAssistant"));
            assert!(render(FORM).contains("雨天备选"));
            for (i, _) in source.char_indices() {
                let prefix = stream_prefix(&source[..i]);
                assert!(prefix.len() <= "前言\n".len(), "{prefix}");
            }
        }
    }
    #[test]
    fn standard_forms_and_columns_survive_plain_text_and_partial_streams() {
        let program = r#"前文
~~~openui-lang
root=Stack([Card([
 CardHeader("行程"), overview, form, TextContent(data.message)
])], "column")
overview=Table([Col("日期", ["周一","周二"]),Col("站点",["深圳","珠海"])])
form=Form("trip",Buttons([submit]),[FormControl("偏好",mode),FormControl("密码",secret)])
secret=Input("pw",null,"password")
mode=Select("choice",[SelectItem("a","火车"),SelectItem("b","飞机")])
submit=Button("提交",@ToAssistant("confirm"))
data=Query("http_json",{url:"https://example.org"},null,3)
~~~
后文"#;
        let out = render(program);
        for item in [
            "前文",
            "行程",
            "日期 周二 · 站点 珠海",
            "1. 偏好（火车 / 飞机）",
            "直接回复",
            "后文",
        ] {
            assert!(out.contains(item), "{out}");
        }
        for item in [
            "密码",
            "column",
            "http_json",
            "example.org",
            "Stack(",
            "@ToAssistant",
        ] {
            assert!(!out.contains(item), "{out}");
        }
        for (at, _) in program.char_indices() {
            let prefix = stream_prefix(&program[..at]);
            assert!(prefix.len() <= "前文\n".len(), "{prefix}");
        }
    }

    #[test]
    fn plain_markdown_code_examples_and_unresolved_values_are_safe() {
        let markdown = "代码\n~~~~md\n~~~openui\nroot = Stack([])\n~~~\n~~~~";
        assert_eq!(render(markdown), markdown);
        assert_eq!(render("普通回复"), "普通回复");
        assert_eq!(render("~~~openui\nroot = Stack([bad])"), FALLBACK);
        assert_eq!(
            render("root = Stack([cycle])\ncycle = Panel([cycle])"),
            FALLBACK
        );
        let chart = render(
            r#"root = Stack([LineChart("速度","并发","tok/s",[1,2],[80,160]),Metric("任务",$dwoTasks,"项")])"#,
        );
        assert!(chart.contains("2 → 160"));
        assert!(!chart.contains("$dwoTasks"));
    }
}
