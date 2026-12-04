// test/sync_harness/seat_host_1_test.dart
// 🖥️ الشاشة 1 من اختبار الشاشات (seats_test.dart): عملية مستقلة تفتح القاعدة المشتركة وتنفّذ
// ما يطلبه المنسّق. لا تُشغَّل وحدها — claude_test_marathon.bat يشغّل الملفات الاثني عشر معاً.
import 'seat_link.dart';

void main() => hostSeat(1);
