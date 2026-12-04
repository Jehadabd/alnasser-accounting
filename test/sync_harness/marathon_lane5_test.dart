// test/sync_harness/marathon_lane5_test.dart
// ⚡ المسار 5 من مسارات الماراثون المتوازية — كل مسار عملية منفصلة بقاعدته في test_results\marathon_lane5
// التشغيل: claude_test_marathon.bat (يشغّل المسارات معاً بـ --concurrency)
import 'marathon_test.dart' as marathon;

void main() => marathon.marathon(lane: 5);
