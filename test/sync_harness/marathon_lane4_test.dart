// test/sync_harness/marathon_lane4_test.dart
// ⚡ المسار 4 من مسارات الماراثون المتوازية — كل مسار عملية منفصلة بقاعدته في test_results\marathon_lane4
// التشغيل: claude_test_marathon.bat (يشغّل المسارات معاً بـ --concurrency)
import 'marathon_test.dart' as marathon;

void main() => marathon.marathon(lane: 4);
