// test/sync_harness/marathon_lane6_test.dart
// ⚡ المسار 6 من مسارات الماراثون المتوازية — كل مسار عملية منفصلة بقاعدته في test_results\marathon_lane6
// التشغيل: claude_test_marathon.bat (يشغّل المسارات معاً بـ --concurrency)
import 'marathon_test.dart' as marathon;

void main() => marathon.marathon(lane: 6);
