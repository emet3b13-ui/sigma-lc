-- ============================================================
-- SIGMA LC — الجولة 3 (v5)
-- يُنفَّذ بعد schema-fix.sql و schema-fix-round2.sql.
-- آمن عند إعادة التشغيل (idempotent): كل إضافة محمية بـ IF NOT EXISTS
-- أو ON CONFLICT DO NOTHING أو DROP ... IF EXISTS.
-- نفّذ من Supabase Dashboard ← SQL Editor ← لصق الملف كاملاً ← Run.
-- ============================================================

-- ============================================================
-- القسم 1: أدوار جديدة (c) — logistics / cfo / finance_manager
-- المدير (manager) هو المشرف/الأدمن الوحيد، ولا يوجد دور admin منفصل.
-- ============================================================

-- 1-أ) توسيع قيد الدور إن وُجد (ديناميكي مثل movement_type في الجولة 1):
--     إن كان هناك قيد CHECK على role يحتوي manager ولا يحتوي logistics،
--     يُحذف ثم يُعاد إنشاؤه بالقائمة الستة. إن لم يوجد قيد أصلاً، يُنشأ.
DO $$
DECLARE
  c RECORD;
  d text;
BEGIN
  FOR c IN
    SELECT conname, pg_get_constraintdef(oid) AS def
    FROM pg_constraint
    WHERE conrelid = 'public.org_members'::regclass AND contype = 'c'
  LOOP
    d := c.def;
    IF d ILIKE '%role%' AND d ILIKE '%manager%' AND d NOT ILIKE '%logistics%' THEN
      EXECUTE 'ALTER TABLE public.org_members DROP CONSTRAINT ' || quote_ident(c.conname);
    END IF;
  END LOOP;
END $$;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid = 'public.org_members'::regclass
      AND pg_get_constraintdef(oid) ILIKE '%logistics%'
  ) THEN
    ALTER TABLE public.org_members
      ADD CONSTRAINT org_members_role_check
      CHECK (role IN ('manager', 'accountant', 'viewer', 'logistics', 'cfo', 'finance_manager'));
  END IF;
END $$;

-- 1-ب) دوال الصلاحيات — نفس دلالات الجولة 1 (لا تتغير):
--     can_write = manager/accountant فقط.
--     can_admin = manager فقط (المدير هو المشرف/الأدمن).
CREATE OR REPLACE FUNCTION public.can_write(p_org uuid)
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
  SELECT COALESCE(public.user_org_role(p_org) IN ('manager', 'accountant'), false);
$$;

CREATE OR REPLACE FUNCTION public.can_admin(p_org uuid)
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
  SELECT COALESCE(public.user_org_role(p_org) = 'manager', false);
$$;

-- 1-ج) دالة جديدة: can_logistics — من يحق له تعديل حقول الشحن فقط
--     (مدير / محاسب / مسؤولة اللوجستيكس).
CREATE OR REPLACE FUNCTION public.can_logistics(p_org uuid)
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
  SELECT COALESCE(public.user_org_role(p_org) IN ('manager', 'accountant', 'logistics'), false);
$$;

-- 1-د) RPC: تحديث حقول الشحن فقط في الاعتماد (c2).
--     مسؤولة اللوجستيكس لا تحدّث الجدول مباشرة إطلاقاً — التعديل يتم
--     عبر هذه الدالة فقط، وهي تحدّث الأعمدة الثلاثة فقط لا غير.
CREATE OR REPLACE FUNCTION public.update_lc_shipping(
  p_org_id uuid,
  p_id uuid,
  p_shipping_company text,
  p_insurance_company text,
  p_shipping_method text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path TO 'public'
AS $$
BEGIN
  IF NOT public.can_logistics(p_org_id) THEN
    RAISE EXCEPTION 'تعديل حقول الشحن للمدير أو المحاسب أو مسؤولة اللوجستيكس فقط.';
  END IF;
  UPDATE public.foreign_purchases_2026
  SET shipping_company = p_shipping_company,
      insurance_company = p_insurance_company,
      shipping_method = p_shipping_method
  WHERE id = p_id AND org_id = p_org_id;
  RETURN FOUND;
END;
$$;

GRANT EXECUTE ON FUNCTION public.update_lc_shipping(uuid, uuid, text, text, text) TO authenticated;

-- ============================================================
-- القسم 2: صورة الملف الشخصي (r) — عمود avatar_url + حاوية avatars
-- ============================================================

-- 2-أ) عمود رابط الصورة في org_members
ALTER TABLE public.org_members
  ADD COLUMN IF NOT EXISTS avatar_url text;

-- 2-ب) RPC: المستخدم يغيّر صورته بنفسه — يحدّث عمود الصورة فقط،
--     ولصفه هو فقط (user_id = auth.uid()). لا يسمح بتغيير الدور أو الحالة.
--     المدير يغيّر صورة أي مستخدم بتحديث مباشر (سياسة المدير موجودة).
CREATE OR REPLACE FUNCTION public.update_my_avatar(p_avatar_url text)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
BEGIN
  UPDATE public.org_members
  SET avatar_url = p_avatar_url
  WHERE user_id = auth.uid();
  RETURN FOUND;
END;
$$;

GRANT EXECUTE ON FUNCTION public.update_my_avatar(text) TO authenticated;

-- 2-ج) حاوية التخزين avatars (قراءة عامة، رفع للأعضاء فقط)
--     بنفس نمط حاوية chat-files في الجولة 2 — بلا أي سياسة ALL.
INSERT INTO storage.buckets (id, name, public)
VALUES ('avatars', 'avatars', true)
ON CONFLICT (id) DO NOTHING;

DROP POLICY IF EXISTS avatars_sel ON storage.objects;
CREATE POLICY avatars_sel ON storage.objects
  FOR SELECT USING (bucket_id = 'avatars');

DROP POLICY IF EXISTS avatars_ins ON storage.objects;
CREATE POLICY avatars_ins ON storage.objects
  FOR INSERT TO authenticated WITH CHECK (bucket_id = 'avatars');

DROP POLICY IF EXISTS avatars_del ON storage.objects;
CREATE POLICY avatars_del ON storage.objects
  FOR DELETE TO authenticated USING (bucket_id = 'avatars');

-- ============================================================
-- القسم 3: بيانات الشركة (o, p) — 4 أعمدة + سياسة تحديث للمدير
-- ============================================================

ALTER TABLE public.organizations
  ADD COLUMN IF NOT EXISTS tax_registration_no text,
  ADD COLUMN IF NOT EXISTS commercial_register_no text,
  ADD COLUMN IF NOT EXISTS import_card_no text,
  ADD COLUMN IF NOT EXISTS main_address text;

-- جدول organizations كان فيه org_insert + org_select فقط (بلا UPDATE) —
-- أضف سياسة تحديث للمدير فقط (المشرف/الأدمن) عبر can_admin.
DROP POLICY IF EXISTS org_upd_admin ON public.organizations;
CREATE POLICY org_upd_admin ON public.organizations
  FOR UPDATE TO authenticated
  USING (public.can_admin(id))
  WITH CHECK (public.can_admin(id));

-- ============================================================
-- القسم 4: أخبار الشحن في الشريط المتحرك (j) — جدول ticker_news
-- الأخبار يكتبها المدير من لوحة التحكم — لا يوجد مصدر أخبار خارجي متصل.
-- ============================================================

CREATE TABLE IF NOT EXISTS public.ticker_news (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  org_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  title text NOT NULL,
  is_active boolean NOT NULL DEFAULT true,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.ticker_news ENABLE ROW LEVEL SECURITY;

-- القراءة: أي عضو في نفس المنشأة
DROP POLICY IF EXISTS ticker_news_sel ON public.ticker_news;
CREATE POLICY ticker_news_sel ON public.ticker_news
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.org_members m
      WHERE m.org_id = ticker_news.org_id
        AND m.user_id = auth.uid()
        AND COALESCE(m.is_active, true)
    )
  );

-- الإضافة: المدير فقط
DROP POLICY IF EXISTS ticker_news_ins ON public.ticker_news;
CREATE POLICY ticker_news_ins ON public.ticker_news
  FOR INSERT TO authenticated
  WITH CHECK (public.can_admin(org_id));

-- التعديل: المدير فقط
DROP POLICY IF EXISTS ticker_news_upd ON public.ticker_news;
CREATE POLICY ticker_news_upd ON public.ticker_news
  FOR UPDATE TO authenticated
  USING (public.can_admin(org_id))
  WITH CHECK (public.can_admin(org_id));

-- الحذف: المدير فقط
DROP POLICY IF EXISTS ticker_news_del ON public.ticker_news;
CREATE POLICY ticker_news_del ON public.ticker_news
  FOR DELETE TO authenticated
  USING (public.can_admin(org_id));

-- إتاحة الجدول في Realtime (اختياري — يُتجاهل الخطأ إن لم توجد النشرة)
DO $$
BEGIN
  BEGIN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.ticker_news;
  EXCEPTION WHEN OTHERS THEN
    NULL;
  END;
END $$;

-- ============================================================
-- القسم 5: بذور صلاحيات الصفحات (c) — الأدوار الجديدة + الشاشتان الجديدتان
-- 13 شاشة × 6 أدوار. لا تُكتب فوق أي صف موجود (ON CONFLICT DO NOTHING).
-- ============================================================

INSERT INTO public.page_permissions (org_id, role, screen, can_view, can_write, can_delete, can_export)
SELECT o.id, r.role, s.screen,
  CASE
    WHEN r.role = 'manager' THEN true
    WHEN r.role = 'accountant' AND s.screen NOT IN ('users', 'control') THEN true
    WHEN r.role = 'cfo' AND s.screen IN ('dash', 'lc', 'stock', 'moves', 'items', 'logistics', 'audit', 'analysis', 'finstmt') THEN true
    WHEN r.role = 'finance_manager' AND s.screen IN ('dash', 'lc', 'stock', 'moves', 'items', 'logistics', 'analysis', 'finstmt') THEN true
    WHEN r.role = 'logistics' AND s.screen IN ('dash', 'logistics', 'lc', 'moves', 'stock', 'partners', 'analysis') THEN true
    WHEN r.role = 'viewer' AND s.screen IN ('dash', 'lc', 'stock', 'moves', 'items') THEN true
    ELSE false END,
  CASE
    WHEN r.role = 'manager' THEN true
    WHEN r.role = 'accountant' AND s.screen NOT IN ('users', 'control') THEN true
    ELSE false END,
  CASE WHEN r.role = 'manager' THEN true ELSE false END,
  CASE
    WHEN r.role = 'manager' THEN true
    WHEN r.role = 'accountant' AND s.screen NOT IN ('users', 'control') THEN true
    WHEN r.role = 'cfo' AND s.screen IN ('dash', 'lc', 'stock', 'moves', 'items', 'logistics', 'audit', 'analysis', 'finstmt') THEN true
    WHEN r.role = 'finance_manager' AND s.screen IN ('dash', 'lc', 'stock', 'moves', 'items', 'logistics', 'analysis', 'finstmt') THEN true
    WHEN r.role = 'logistics' AND s.screen IN ('dash', 'logistics', 'lc', 'moves', 'stock', 'partners', 'analysis') THEN true
    ELSE false END
FROM public.organizations o
CROSS JOIN (VALUES ('manager'), ('accountant'), ('viewer'), ('logistics'), ('cfo'), ('finance_manager')) AS r(role)
CROSS JOIN (VALUES ('dash'), ('lc'), ('stock'), ('moves'), ('items'), ('partners'), ('import'), ('audit'), ('users'), ('logistics'), ('control'), ('analysis'), ('finstmt')) AS s(screen)
ON CONFLICT (org_id, role, screen) DO NOTHING;

-- ============================================================
-- تحقق (نفّذها منفصلة بعد نجاح الملف — للاطمئنان فقط):
-- 1) SELECT routine_name FROM information_schema.routines
--    WHERE routine_schema='public' AND routine_name IN ('update_lc_shipping','update_my_avatar','can_logistics');
--    -- المتوقع: 3 صفوف
-- 2) SELECT column_name FROM information_schema.columns
--    WHERE table_schema='public' AND table_name='org_members' AND column_name='avatar_url';
--    -- المتوقع: صف واحد
-- 3) SELECT column_name FROM information_schema.columns
--    WHERE table_schema='public' AND table_name='organizations'
--      AND column_name IN ('tax_registration_no','commercial_register_no','import_card_no','main_address');
--    -- المتوقع: 4 صفوف
-- 4) SELECT id, public FROM storage.buckets WHERE id IN ('avatars','chat-files');
--    -- المتوقع: صفان، public=true
-- 5) SELECT role, COUNT(*) FROM public.page_permissions GROUP BY role ORDER BY role;
--    -- المتوقع: 13 صفاً لكل دور (13 شاشة) — 78 صفاً لكل منشأة
-- 6) SELECT policyname, cmd FROM pg_policies
--    WHERE schemaname='public' AND tablename IN ('ticker_news','organizations')
--    ORDER BY tablename, cmd;
--    -- المتوقع: ticker_news لها 4 سياسات (SELECT/INSERT/UPDATE/DELETE)، وبلا سياسة ALL؛
--    -- organizations لها org_upd_admin للـ UPDATE.
-- 7) SELECT pg_get_constraintdef(oid) FROM pg_constraint
--    WHERE conrelid='public.org_members'::regclass AND pg_get_constraintdef(oid) ILIKE '%logistics%';
--    -- المتوقع: قيد الدور بالقائمة الستة (إن وُجد قيد أصلاً).
-- ============================================================
