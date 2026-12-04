-- =========================================================================
-- PRODUCTION SECURITY & PRIVACY CONFIGURATION (RLS + SERVER-SIDE TELEGRAM)
-- Protects customer phone numbers/details and hides Telegram bot credentials
-- from public visitors while keeping the portfolio, calendar, and Admin working.
-- =========================================================================

-- 1. Enable pg_net for server-side Telegram booking alerts
CREATE EXTENSION IF NOT EXISTS pg_net;

-- Helper to safely escape user text for Telegram HTML parse_mode
CREATE OR REPLACE FUNCTION public.escape_telegram_html(p_text text)
RETURNS text
LANGUAGE sql
IMMUTABLE
AS $$
  SELECT replace(replace(replace(coalesce(p_text, ''), '&', '&amp;'), '<', '&lt;'), '>', '&gt;');
$$;

-- Server-side trigger function: sends Telegram booking alert privately from PostgreSQL
CREATE OR REPLACE FUNCTION public.notify_telegram_on_new_booking()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_enabled boolean;
  v_token text;
  v_chat_id text;
  v_msg text;
  v_time_str text;
BEGIN
  -- Skip automated health-check test rows
  IF NEW.id LIKE 'b-test-%' THEN
    RETURN NEW;
  END IF;

  SELECT telegram_notifications_enabled, btrim(telegram_bot_token), btrim(telegram_chat_id)
    INTO v_enabled, v_token, v_chat_id
    FROM public.settings
   WHERE id = 1;

  IF coalesce(v_enabled, false) AND coalesce(v_token, '') <> '' AND coalesce(v_chat_id, '') <> '' THEN
    v_time_str := to_char(coalesce(NEW.created_at, now()) AT TIME ZONE 'Asia/Vientiane', 'DD/MM/YYYY HH24:MI:SS');

    v_msg := '<b>🔔 ມີການຈອງຄິວໃໝ່! (New Booking)</b>' || E'\n\n'
          || '👤 <b>ຊື່ລູກຄ້າ:</b> ' || public.escape_telegram_html(NEW.client_name) || E'\n'
          || '📞 <b>ເບີໂທ:</b> ' || public.escape_telegram_html(NEW.client_phone) || E'\n'
          || '📅 <b>ວັນທີຈອງ:</b> ' || public.escape_telegram_html(NEW.booking_date::text) || E'\n'
          || '📦 <b>ແພັກເກດ:</b> ' || public.escape_telegram_html(coalesce(nullif(btrim(NEW.package_name), ''), 'ບໍ່ໄດ້ລະບຸ')) || E'\n';

    IF coalesce(btrim(NEW.custom_details), '') <> '' THEN
      v_msg := v_msg || '📝 <b>ລາຍລະອຽດງານ:</b> ' || public.escape_telegram_html(NEW.custom_details) || E'\n';
    END IF;

    IF coalesce(btrim(NEW.custom_budget), '') <> '' THEN
      v_msg := v_msg || '💰 <b>ງົບປະມານສະເໜີ:</b> ' || public.escape_telegram_html(NEW.custom_budget) || E'\n';
    END IF;

    v_msg := v_msg || '⏰ <b>ເວລາບັນທຶກ:</b> ' || v_time_str || E'\n\n'
          || '<i>📱 ກະລຸນາກວດສອບໃນລະບົບ Admin Dashboard</i>';

    PERFORM net.http_post(
      url := 'https://api.telegram.org/bot' || v_token || '/sendMessage',
      headers := '{"Content-Type": "application/json"}'::jsonb,
      body := jsonb_build_object(
        'chat_id', v_chat_id,
        'text', v_msg,
        'parse_mode', 'HTML'
      )
    );
  END IF;

  RETURN NEW;
EXCEPTION
  WHEN OTHERS THEN
    RAISE WARNING 'Telegram notification trigger warning: %', SQLERRM;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_notify_telegram_on_new_booking ON public.bookings;
CREATE TRIGGER trg_notify_telegram_on_new_booking
  AFTER INSERT ON public.bookings
  FOR EACH ROW
  EXECUTE FUNCTION public.notify_telegram_on_new_booking();

-- =========================================================================
-- 2. ENABLE ROW LEVEL SECURITY ON ALL PUBLIC TABLES
-- =========================================================================
ALTER TABLE public.albums ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.photos ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.pricing_packages ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.bookings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.page_views ENABLE ROW LEVEL SECURITY;

-- =========================================================================
-- 3. LEAST-PRIVILEGE TABLE & COLUMN GRANTS
-- =========================================================================

-- Public read-only tables for visitors; full access for authenticated Admin
REVOKE ALL ON public.albums FROM anon;
REVOKE ALL ON public.photos FROM anon;
REVOKE ALL ON public.pricing_packages FROM anon;
GRANT SELECT ON public.albums, public.photos, public.pricing_packages TO anon;
GRANT ALL ON public.albums, public.photos, public.pricing_packages TO authenticated, service_role;

-- Settings: hide telegram_bot_token, telegram_chat_id, telegram_notifications_enabled from anon
REVOKE ALL ON public.settings FROM anon;
GRANT SELECT (
  id,
  promotion_text,
  qr_code_url,
  whatsapp_number,
  facebook_page_url,
  bank_name,
  bank_account_name,
  bank_account_number,
  hero_background_url,
  featured_album_id,
  updated_at,
  promo_popup_enabled,
  promo_popup_title,
  promo_popup_pkg1_name,
  promo_popup_pkg1_price,
  promo_popup_pkg1_orig_price,
  promo_popup_pkg1_desc,
  promo_popup_pkg2_name,
  promo_popup_pkg2_price,
  promo_popup_pkg2_orig_price,
  promo_popup_pkg2_desc
) ON public.settings TO anon;
GRANT ALL ON public.settings TO authenticated, service_role;

-- Bookings: anon can ONLY read (id, booking_date, status) for calendar availability,
-- and can INSERT new pending bookings. Client names/phones/details are private to Admin!
REVOKE ALL ON public.bookings FROM anon;
GRANT SELECT (id, booking_date, status) ON public.bookings TO anon;
GRANT INSERT (
  id,
  client_name,
  client_phone,
  booking_date,
  package_name,
  custom_details,
  custom_budget,
  status,
  created_at
) ON public.bookings TO anon;
GRANT ALL ON public.bookings TO authenticated, service_role;

-- Page views: anon can insert visits and read total count; cannot modify/delete
REVOKE ALL ON public.page_views FROM anon;
GRANT SELECT, INSERT ON public.page_views TO anon;
GRANT ALL ON public.page_views TO authenticated, service_role;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO anon, authenticated, service_role;

-- =========================================================================
-- 4. CLEAN & RE-CREATE RLS POLICIES
-- =========================================================================
DO $$
DECLARE
  r record;
BEGIN
  FOR r IN
    SELECT policyname, tablename
      FROM pg_policies
     WHERE schemaname = 'public'
       AND tablename IN ('albums', 'photos', 'pricing_packages', 'settings', 'bookings', 'page_views')
  LOOP
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', r.policyname, r.tablename);
  END LOOP;
END $$;

-- ALBUMS
CREATE POLICY "Public read albums" ON public.albums FOR SELECT USING (true);
CREATE POLICY "Admin insert albums" ON public.albums FOR INSERT TO authenticated
  WITH CHECK (((select auth.jwt()) ->> 'email') = 'takong.nov25@gmail.com');
CREATE POLICY "Admin update albums" ON public.albums FOR UPDATE TO authenticated
  USING (((select auth.jwt()) ->> 'email') = 'takong.nov25@gmail.com')
  WITH CHECK (((select auth.jwt()) ->> 'email') = 'takong.nov25@gmail.com');
CREATE POLICY "Admin delete albums" ON public.albums FOR DELETE TO authenticated
  USING (((select auth.jwt()) ->> 'email') = 'takong.nov25@gmail.com');

-- PHOTOS
CREATE POLICY "Public read photos" ON public.photos FOR SELECT USING (true);
CREATE POLICY "Admin insert photos" ON public.photos FOR INSERT TO authenticated
  WITH CHECK (((select auth.jwt()) ->> 'email') = 'takong.nov25@gmail.com');
CREATE POLICY "Admin update photos" ON public.photos FOR UPDATE TO authenticated
  USING (((select auth.jwt()) ->> 'email') = 'takong.nov25@gmail.com')
  WITH CHECK (((select auth.jwt()) ->> 'email') = 'takong.nov25@gmail.com');
CREATE POLICY "Admin delete photos" ON public.photos FOR DELETE TO authenticated
  USING (((select auth.jwt()) ->> 'email') = 'takong.nov25@gmail.com');

-- PRICING PACKAGES
CREATE POLICY "Public read pricing_packages" ON public.pricing_packages FOR SELECT USING (true);
CREATE POLICY "Admin insert pricing_packages" ON public.pricing_packages FOR INSERT TO authenticated
  WITH CHECK (((select auth.jwt()) ->> 'email') = 'takong.nov25@gmail.com');
CREATE POLICY "Admin update pricing_packages" ON public.pricing_packages FOR UPDATE TO authenticated
  USING (((select auth.jwt()) ->> 'email') = 'takong.nov25@gmail.com')
  WITH CHECK (((select auth.jwt()) ->> 'email') = 'takong.nov25@gmail.com');
CREATE POLICY "Admin delete pricing_packages" ON public.pricing_packages FOR DELETE TO authenticated
  USING (((select auth.jwt()) ->> 'email') = 'takong.nov25@gmail.com');

-- SETTINGS
CREATE POLICY "Public read settings" ON public.settings FOR SELECT USING (true);
CREATE POLICY "Admin insert settings" ON public.settings FOR INSERT TO authenticated
  WITH CHECK (((select auth.jwt()) ->> 'email') = 'takong.nov25@gmail.com');
CREATE POLICY "Admin update settings" ON public.settings FOR UPDATE TO authenticated
  USING (((select auth.jwt()) ->> 'email') = 'takong.nov25@gmail.com')
  WITH CHECK (((select auth.jwt()) ->> 'email') = 'takong.nov25@gmail.com');
CREATE POLICY "Admin delete settings" ON public.settings FOR DELETE TO authenticated
  USING (((select auth.jwt()) ->> 'email') = 'takong.nov25@gmail.com');

-- BOOKINGS
CREATE POLICY "Public read booking dates" ON public.bookings FOR SELECT USING (true);
CREATE POLICY "Public insert pending bookings" ON public.bookings FOR INSERT
  WITH CHECK (
    booking_date IS NOT NULL
    AND length(btrim(client_name)) > 0
    AND length(btrim(client_phone)) > 0
    AND status = 'pending'
  );
CREATE POLICY "Admin update bookings" ON public.bookings FOR UPDATE TO authenticated
  USING (((select auth.jwt()) ->> 'email') = 'takong.nov25@gmail.com')
  WITH CHECK (((select auth.jwt()) ->> 'email') = 'takong.nov25@gmail.com');
CREATE POLICY "Admin delete bookings" ON public.bookings FOR DELETE TO authenticated
  USING (((select auth.jwt()) ->> 'email') = 'takong.nov25@gmail.com');

-- PAGE VIEWS
CREATE POLICY "Public read page_views" ON public.page_views FOR SELECT USING (true);
CREATE POLICY "Public insert page_views" ON public.page_views FOR INSERT WITH CHECK (true);

-- STORAGE (tighten admin write policies specifically to admin email)
DROP POLICY IF EXISTS "Admin insert portfolio images" ON storage.objects;
DROP POLICY IF EXISTS "Admin update portfolio images" ON storage.objects;
DROP POLICY IF EXISTS "Admin delete portfolio images" ON storage.objects;

CREATE POLICY "Admin insert portfolio images" ON storage.objects
  FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'portfolio' AND ((select auth.jwt()) ->> 'email') = 'takong.nov25@gmail.com');

CREATE POLICY "Admin update portfolio images" ON storage.objects
  FOR UPDATE TO authenticated
  USING (bucket_id = 'portfolio' AND ((select auth.jwt()) ->> 'email') = 'takong.nov25@gmail.com')
  WITH CHECK (bucket_id = 'portfolio' AND ((select auth.jwt()) ->> 'email') = 'takong.nov25@gmail.com');

CREATE POLICY "Admin delete portfolio images" ON storage.objects
  FOR DELETE TO authenticated
  USING (bucket_id = 'portfolio' AND ((select auth.jwt()) ->> 'email') = 'takong.nov25@gmail.com');
