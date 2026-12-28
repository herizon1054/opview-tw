// 繁體中文（台灣用語）→ 簡體中文（大陸用語）
//
// App 的中文只寫一份繁體，簡體在顯示時轉換：先比對詞（號誌→信号灯、設定→设置、螢幕→屏幕…，長的優先），
// 沒有對到的再逐字轉。對照表由 tool/i18n/gen_hans.py 從 hans_words.txt 產生，Android 端用同一份（ZhHans.kt）。
// 轉過的字再轉一次結果相同（tr 裡面包 tr 也不會錯），test/zh_hans_test.dart 會檢查。
import 'zh_hans_table.dart';

final Map<int, int> _chars = {
  for (var i = 0; i < hansFrom.length; i++) hansFrom.codeUnitAt(i): hansTo.codeUnitAt(i),
};

// 詞的第一個字 → 這個字開頭的詞，長的在前
final Map<int, List<String>> _words = () {
  final m = <int, List<String>>{};
  for (final k in hansWords.keys) {
    (m[k.codeUnitAt(0)] ??= []).add(k);
  }
  for (final l in m.values) {
    l.sort((a, b) => b.length.compareTo(a.length));
  }
  return m;
}();

// 畫面每次重繪都會問同樣的字串；帶數字的字串會一直變，滿了就清掉重來
final Map<String, String> _cache = {};
const _cacheMax = 1500;

/// 轉成簡體（大陸用語）
String toHans(String s) {
  final hit = _cache[s];
  if (hit != null) return hit;
  final b = StringBuffer();
  var i = 0;
  scan:
  while (i < s.length) {
    final c = s.codeUnitAt(i);
    for (final w in _words[c] ?? const <String>[]) {
      if (s.startsWith(w, i)) {
        b.write(hansWords[w]);
        i += w.length;
        continue scan;
      }
    }
    b.writeCharCode(_chars[c] ?? c);
    i++;
  }
  if (_cache.length >= _cacheMax) _cache.clear();
  return _cache[s] = b.toString();
}

/// 只逐字轉簡體，不換用語（語音指令比對、comma 傳來的警示文字）
String toHansChars(String s) {
  final u = s.codeUnits;
  if (!u.any(_chars.containsKey)) return s;
  return String.fromCharCodes([for (final c in u) _chars[c] ?? c]);
}
