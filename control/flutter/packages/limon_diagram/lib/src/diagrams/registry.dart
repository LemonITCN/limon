import '../diagram.dart';
import '../source.dart';
import 'class_diagram.dart';
import 'er.dart';
import 'flowchart.dart';
import 'gantt.dart';
import 'git_graph.dart';
import 'journey.dart';
import 'mindmap.dart';
import 'pie.dart';
import 'quadrant.dart';
import 'sequence.dart';
import 'state.dart';
import 'timeline.dart';

DiagramModel parseModel(Preprocessed pre) {
  final first = pre.lines.first;
  final kw = RegExp(r'^\s*([A-Za-z][A-Za-z0-9\-]*)').firstMatch(first.text)?[1]?.toLowerCase() ?? '';
  switch (kw) {
    case 'graph':
    case 'flowchart':
    case 'flowchart-elk':
      return parseFlowchart(pre);
    case 'sequencediagram':
      return parseSequence(pre);
    case 'classdiagram':
    case 'classdiagram-v2':
      return parseClassDiagram(pre);
    case 'statediagram':
    case 'statediagram-v2':
      return parseStateDiagram(pre);
    case 'erdiagram':
      return parseEr(pre);
    case 'gantt':
      return parseGantt(pre);
    case 'pie':
      return parsePie(pre);
    case 'mindmap':
      return parseMindmap(pre);
    case 'timeline':
      return parseTimeline(pre);
    case 'journey':
      return parseJourney(pre);
    case 'quadrantchart':
      return parseQuadrant(pre);
    case 'gitgraph':
      return parseGitGraph(pre);
  }
  if (kw.isEmpty) throw DiagramException('第一行应当写图的类型（如 flowchart TD、sequenceDiagram）', first.no);
  throw DiagramException('不支持的图类型「$kw」', first.no);
}
