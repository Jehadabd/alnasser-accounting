// test/sync_harness/seat_host_2_test.dart
// 🖥️ الشاشة 2 من اختبار الشاشات (seats_test.dart): عملية مستقلة تفتح القاعدة المشتركة وتنفّذ
// ما يطلبه المنسّق. لا تُشغَّل وحدها — claude_test_marathon.bat يشغّل الملفات الاثني عشر معاً.
import 'seat_link.dart';

void main() => hostSeat(2);
