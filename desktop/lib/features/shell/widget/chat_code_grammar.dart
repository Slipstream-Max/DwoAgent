import 'package:re_highlight/languages/bash.dart';
import 'package:re_highlight/languages/c.dart';
import 'package:re_highlight/languages/cmake.dart';
import 'package:re_highlight/languages/cpp.dart';
import 'package:re_highlight/languages/csharp.dart';
import 'package:re_highlight/languages/css.dart';
import 'package:re_highlight/languages/dart.dart';
import 'package:re_highlight/languages/diff.dart';
import 'package:re_highlight/languages/dockerfile.dart';
import 'package:re_highlight/languages/dos.dart';
import 'package:re_highlight/languages/go.dart';
import 'package:re_highlight/languages/graphql.dart';
import 'package:re_highlight/languages/ini.dart';
import 'package:re_highlight/languages/java.dart';
import 'package:re_highlight/languages/javascript.dart';
import 'package:re_highlight/languages/json.dart';
import 'package:re_highlight/languages/kotlin.dart';
import 'package:re_highlight/languages/latex.dart';
import 'package:re_highlight/languages/lua.dart';
import 'package:re_highlight/languages/makefile.dart';
import 'package:re_highlight/languages/markdown.dart';
import 'package:re_highlight/languages/nginx.dart';
import 'package:re_highlight/languages/objectivec.dart';
import 'package:re_highlight/languages/perl.dart';
import 'package:re_highlight/languages/php.dart';
import 'package:re_highlight/languages/powershell.dart';
import 'package:re_highlight/languages/protobuf.dart';
import 'package:re_highlight/languages/python.dart';
import 'package:re_highlight/languages/r.dart';
import 'package:re_highlight/languages/ruby.dart';
import 'package:re_highlight/languages/rust.dart';
import 'package:re_highlight/languages/scala.dart';
import 'package:re_highlight/languages/scss.dart';
import 'package:re_highlight/languages/shell.dart';
import 'package:re_highlight/languages/sql.dart';
import 'package:re_highlight/languages/swift.dart';
import 'package:re_highlight/languages/typescript.dart';
import 'package:re_highlight/languages/vue.dart';
import 'package:re_highlight/languages/xml.dart';
import 'package:re_highlight/languages/yaml.dart';
import 'package:re_highlight/re_highlight.dart';

// Shell grammars recognize built-ins but leave external tools like git and
// cargo unstyled. Match command positions and options outside quoted strings.
Mode _commandGrammar(Mode base) => base.copyWith(
  Mode(
    contains: <Mode>[
      Mode(scope: 'option', match: r'(?<!\S)--?[a-zA-Z][\w-]*'),
      Mode(scope: 'number', match: r'(?<!\S)-?\d+(?:\.\d+)?(?=\s|$)'),
      ...base.contains as List<Mode>,
      Mode(
        scope: 'command',
        match:
            r'(?:^|(?<=[|&;]))[ \t]*(?:\$[ \t]+)?'
            r'[a-zA-Z_./\\][\w.:/\\-]*(?=\s|[|&;]|$)',
      ),
      Mode(scope: 'operator', match: r'[|&;]+|>>?|<<?'),
    ],
  ),
);

// Dart initializes these grammars on first use. Keep embedded languages
// together (e.g. JSX needs XML, HTML can contain scripts and stylesheets).
final _commands = Highlight()
  ..registerLanguages({
    'bash': _commandGrammar(langBash),
    'powershell': _commandGrammar(langPowershell),
    'dos': _commandGrammar(langDos),
    'shell': langShell,
    'dockerfile': langDockerfile,
  });

final _web = Highlight()
  ..registerLanguages({
    'xml': langXml,
    'css': langCss,
    'scss': langScss,
    'graphql': langGraphql,
    'javascript': langJavascript,
    'typescript': langTypescript,
    'vue': langVue,
    'markdown': langMarkdown,
  });

final _code = Highlight();
Highlight? chatCodeGrammar(String name) {
  if (_commands.getLanguage(name) != null) return _commands;
  if (_code.getLanguage(name) != null) return _code;
  final mode = switch (name) {
    'c' || 'h' => langC,
    'cmake' => langCmake,
    'cpp' || 'c++' || 'cc' || 'cxx' || 'hpp' => langCpp,
    'csharp' || 'cs' || 'c#' => langCsharp,
    'dart' => langDart,
    'diff' || 'patch' => langDiff,
    'go' || 'golang' => langGo,
    'ini' || 'toml' => langIni,
    'java' => langJava,
    'json' => langJson,
    'kotlin' || 'kt' || 'kts' => langKotlin,
    'latex' || 'tex' => langLatex,
    'lua' => langLua,
    'makefile' || 'make' || 'mk' => langMakefile,
    'nginx' => langNginx,
    'objectivec' || 'objc' || 'objective-c' => langObjectivec,
    'perl' || 'pl' => langPerl,
    'php' => langPhp,
    'protobuf' || 'proto' => langProtobuf,
    'python' || 'py' || 'ipython' => langPython,
    'r' => langR,
    'ruby' || 'rb' => langRuby,
    'rust' || 'rs' => langRust,
    'scala' => langScala,
    'sql' => langSql,
    'swift' => langSwift,
    'yaml' || 'yml' => langYaml,
    _ => null,
  };
  if (mode == null) return _web.getLanguage(name) == null ? null : _web;
  return _code..registerLanguage(name, mode);
}
