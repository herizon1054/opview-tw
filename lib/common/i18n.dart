// 繁體中文版的 tr()：一律回傳中文。
//
// 離線地圖（offline_map.dart、offline_map_view.dart、map_regions.dart）和 herizon1054/opview 的 main 共用同一份程式，
// 那邊有中英文切換；這裡只留相同的呼叫介面，之後兩邊同步時不用改這三個檔。
import 'package:flutter/foundation.dart';

String tr(String zh, String en) => zh;

class AppLang extends ChangeNotifier {
  AppLang._();
  static final instance = AppLang._();
  static bool get isEn => false;
}
