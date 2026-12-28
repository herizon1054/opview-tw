#!/usr/bin/env python3
"""簡體中文對照表產生器：hans_words.txt（詞）＋ ts_chars.txt（字，OpenCC TSCharacters，Apache-2.0）
→ lib/common/zh_hans_table.dart 與 android/…/ZhHansTable.kt（內容相同，test/zh_hans_test.dart 會核對）"""
import os

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, '..', '..')
# OpenCC 第一選項不適合一般文字的字
FIX = {'著': '着', '乾': '干', '瞭': '了', '妳': '你', '帳': '账', '週': '周', '唸': '念', '佔': '占', '儘': '尽', '慾': '欲',
       '藉': '借', '裏': '里', '裡': '里', '臺': '台', '檯': '台', '麼': '么', '餘': '余', '嚐': '尝'}


def load():
  a, b = open(f'{HERE}/ts_chars.txt', encoding='utf-8').read().split('\n')[:2]
  chars = dict(zip(a, b))
  chars.update(FIX)
  words = {}
  for line in open(f'{HERE}/hans_words.txt', encoding='utf-8'):
    line = line.rstrip('\n')
    if not line.strip() or line.startswith('#'):
      continue
    k, sep, v = line.partition('=')
    assert k and sep and words.get(k, v) == v, line
    words[k] = v
  # 逐字轉就對的不用放進表
  conv = lambda s: ''.join(chars.get(c, c) for c in s)
  longer = lambda k: any(k != x and (x in k or k in x) for x in words)
  words = {k: v for k, v in words.items() if conv(k) != v or longer(k)}
  return chars, words


def check(chars, words):
  """轉過的字再轉一次要一樣：tr 裡面會包 tr，簡體字串可能轉第二次"""
  def hans(s):
    out, i = '', 0
    while i < len(s):
      w = max((k for k in words if s.startswith(k, i)), key=len, default=None)
      out += words[w] if w else chars.get(s[i], s[i])
      i += len(w) if w else 1
    return out
  bad = {k: v for k, v in words.items() if hans(v) != v}
  assert not bad, bad


def main():
  chars, words = load()
  check(chars, words)
  ks = sorted(chars)
  a, b = ''.join(ks), ''.join(chars[k] for k in ks)
  w = sorted(words.items())
  note = '由 tool/i18n/gen_hans.py 產生，不要直接改。單字對照：OpenCC TSCharacters（Apache-2.0，© BYVoid 等）'
  with open(f'{ROOT}/lib/common/zh_hans_table.dart', 'w', encoding='utf-8', newline='\n') as f:
    f.write(f"// {note}\nconst hansFrom = '{a}';\nconst hansTo = '{b}';\nconst hansWords = <String, String>{{\n")
    f.writelines(f"  '{k}': '{v}',\n" for k, v in w)
    f.write('};\n')
  with open(f'{ROOT}/android/app/src/main/kotlin/org/dragonpilot/opview/ZhHansTable.kt', 'w', encoding='utf-8', newline='\n') as f:
    f.write(f'package org.dragonpilot.opview\n\n// {note}\ninternal object ZhHansTable {{\n  const val FROM = "{a}"\n  const val TO = "{b}"\n'
            '  // 一行一組：原文、Tab、簡體\n  const val WORDS = ""')
    f.writelines(f' +\n    "{k}\\t{v}\\n"' for k, v in w)
    f.write('\n}\n')
  print(len(chars), '字', len(w), '詞')


if __name__ == '__main__':
  main()
