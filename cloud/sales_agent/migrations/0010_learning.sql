-- 🧠 تعلّم الموظف الذكي، وسجل أخطائه لشاشة المالك.
-- القاعدة: لا يدخل ذاكرة الموظف شيء إلا بموافقة صاحب المحل، عدا مرادف أثبته طلب حقيقي بمادة واحدة.
-- الأوقات كلها بالمللي ثانية (Date.now()).

-- كلمات بحث لم تجد شيئاً: مادة خام فقط، لا تصل للنموذج. تُحذف بعد 14 يوماً أو حين يتعلّم منها طلب.
CREATE TABLE IF NOT EXISTS search_misses (
  id INTEGER PRIMARY KEY,
  shop_id TEXT NOT NULL,
  conv_id TEXT NOT NULL,
  query_norm TEXT NOT NULL CHECK (length(query_norm) BETWEEN 2 AND 80),
  query TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  UNIQUE (conv_id, query_norm)
);
CREATE INDEX IF NOT EXISTS idx_misses_conv ON search_misses(conv_id, created_at);
CREATE INDEX IF NOT EXISTS idx_misses_time ON search_misses(created_at);

-- مرادف متعلَّم: كلمة الزبون ← مادة واحدة. مرادف واحد لكل كلمة في المحل.
--   active   يستعمله البحث الآن (من طلب بمادة واحدة، أو كتبه صاحب المحل، أو وافق عليه)
--   pending  ينتظر أن يختار صاحب المحل المادة من candidates (طلب فيه عدة مواد)
--   rejected رفضه صاحب المحل: يبقى حتى لا يُقترح مرة ثانية
CREATE TABLE IF NOT EXISTS learned_aliases (
  id INTEGER PRIMARY KEY,
  shop_id TEXT NOT NULL,
  alias_norm TEXT NOT NULL CHECK (length(alias_norm) BETWEEN 2 AND 80),
  alias TEXT NOT NULL,
  pid INTEGER,
  candidates TEXT,
  status TEXT NOT NULL CHECK (status IN ('active', 'pending', 'rejected')),
  source TEXT NOT NULL CHECK (source IN ('order', 'owner')),
  conv_id TEXT,
  hits INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL,
  decided_at INTEGER,
  CHECK (status <> 'active' OR pid IS NOT NULL),
  UNIQUE (shop_id, alias_norm)
);
CREATE INDEX IF NOT EXISTS idx_aliases_status ON learned_aliases(shop_id, status);

-- سؤال لم يعرف الموظف جوابه: صاحب المحل يكتب الجواب مرة واحدة فيصير من «معلومات المحل».
--   open      ينتظر جواب صاحب المحل (asked = كم مرة سُئل)
--   approved  له جواب معتمد يراه الموظف
--   dismissed تجاهله صاحب المحل
CREATE TABLE IF NOT EXISTS shop_faq (
  id INTEGER PRIMARY KEY,
  shop_id TEXT NOT NULL,
  question TEXT NOT NULL CHECK (length(question) BETWEEN 2 AND 300),
  question_norm TEXT NOT NULL,
  answer TEXT,
  status TEXT NOT NULL CHECK (status IN ('open', 'approved', 'dismissed')),
  source TEXT NOT NULL CHECK (source IN ('handoff', 'owner')),
  conv_id TEXT,
  asked INTEGER NOT NULL DEFAULT 1,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  CHECK (status <> 'approved' OR length(answer) > 0),
  UNIQUE (shop_id, question_norm)
);
CREATE INDEX IF NOT EXISTS idx_faq_status ON shop_faq(shop_id, status, updated_at);

-- ردّ كتبه صاحب المحل بنفسه لزبون: مثال على أسلوبه، يراه الموظف بعد موافقته فقط. الأسعار والأرقام تُحذف منه.
CREATE TABLE IF NOT EXISTS reply_examples (
  id INTEGER PRIMARY KEY,
  shop_id TEXT NOT NULL,
  conv_id TEXT,
  question TEXT NOT NULL CHECK (length(question) BETWEEN 2 AND 500),
  question_norm TEXT NOT NULL,
  answer TEXT NOT NULL CHECK (length(answer) BETWEEN 2 AND 700),
  status TEXT NOT NULL CHECK (status IN ('pending', 'approved', 'rejected')),
  used INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL,
  decided_at INTEGER
);
CREATE INDEX IF NOT EXISTS idx_examples_status ON reply_examples(shop_id, status, created_at);

-- أخطاء الموظف الذكي: تظهر في شاشة المالك فقط (لا تيليغرام ولا برنامج المحل). تُحذف بعد 30 يوماً.
-- detail نص تقني فقط، بلا كلام الزبائن.
CREATE TABLE IF NOT EXISTS agent_errors (
  id INTEGER PRIMARY KEY,
  shop_id TEXT NOT NULL,
  platform TEXT,
  kind TEXT NOT NULL,
  detail TEXT,
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_errors_time ON agent_errors(created_at);
CREATE INDEX IF NOT EXISTS idx_errors_shop ON agent_errors(shop_id, created_at);
