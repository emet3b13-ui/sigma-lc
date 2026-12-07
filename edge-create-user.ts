// Supabase Edge Function: create-user
// ينشئ مستخدم Auth جديداً ويضيفه إلى org_members — للمدير فقط.
// تُستدعى من التطبيق عبر: supabase.functions.invoke('create-user', { body: { email, password, role, org_id } })
// لا توجد أي مفاتيح سرية في هذا الملف: مفتاح service_role يُقرأ من متغيرات
// بيئة Edge Function (Deno.env) التي يوفّرها Supabase تلقائياً.
//
// طريقة الإنشاء: المدير يحدّد كلمة مرور أولية؛ المستخدم يدخل بها ثم يغيّرها
// من رابط «نسيت كلمة المرور؟» في صفحة الدخول.
// (لا نستخدم signUp من المتصفح لإنشاء مستخدم آخر، لأنها تسجّل خروج المدير
// وتدخل بالمستخدم الجديد.)

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
};

const SUPABASE_URL = Deno.env.get('SUPABASE_URL')!;
const SERVICE_ROLE_KEY = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
const ANON_KEY = Deno.env.get('SUPABASE_ANON_KEY')!;

Deno.serve(async (req: Request) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }
  try {
    const { email, password, role, org_id } = await req.json();

    if (!email || !password || !role || !org_id) {
      return json({ error: 'البريد وكلمة المرور والدور والمنشأة مطلوبة.' }, 400);
    }
    if (!['manager', 'accountant', 'viewer', 'logistics', 'cfo', 'finance_manager'].includes(role)) {
      return json({ error: 'الدور غير صحيح.' }, 400);
    }
    if (String(password).length < 6) {
      return json({ error: 'كلمة المرور الأولية 6 أحرف على الأقل.' }, 400);
    }

    // 1) التحقق من هوية المتصل: يجب أن يكون مديراً في نفس المنشأة
    const authHeader = req.headers.get('Authorization') ?? '';
    const userClient = createClient(SUPABASE_URL, ANON_KEY, {
      global: { headers: { Authorization: authHeader } },
    });
    const { data: { user: caller }, error: callerErr } = await userClient.auth.getUser();
    if (callerErr || !caller) {
      return json({ error: 'غير مسجّل الدخول.' }, 401);
    }
    const admin = createClient(SUPABASE_URL, SERVICE_ROLE_KEY);
    const { data: membership } = await admin
      .from('org_members')
      .select('role')
      .eq('org_id', org_id)
      .eq('user_id', caller.id)
      .maybeSingle();
    if (!membership || membership.role !== 'manager') {
      return json({ error: 'إضافة المستخدمين للمدير فقط.' }, 403);
    }

    // 2) إنشاء مستخدم Auth (مؤكد البريد فوراً حتى يدخل مباشرة)
    const { data: created, error: createErr } = await admin.auth.admin.createUser({
      email,
      password,
      email_confirm: true,
    });
    if (createErr || !created.user) {
      return json({ error: 'تعذّر إنشاء المستخدم: ' + (createErr?.message ?? 'خطأ غير معروف') }, 400);
    }

    // 3) ربطه بالمنشأة بالدور المطلوب
    const { error: memberErr } = await admin
      .from('org_members')
      .insert({ org_id, user_id: created.user.id, role, is_active: true });
    if (memberErr) {
      // رجوع نظيف: احذف مستخدم Auth حتى لا يبقى حساب بلا عضوية
      await admin.auth.admin.deleteUser(created.user.id);
      return json({ error: 'تعذّر ربط المستخدم بالمنشأة: ' + memberErr.message }, 400);
    }

    return json({ ok: true, user_id: created.user.id }, 200);
  } catch (e) {
    return json({ error: 'خطأ في الخادم: ' + (e instanceof Error ? e.message : String(e)) }, 500);
  }
});

function json(body: unknown, status: number) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  });
}
