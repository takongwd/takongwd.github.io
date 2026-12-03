-- =========================================================================
-- SUPABASE STORAGE SETUP: PUBLIC 'portfolio' BUCKET FOR IMAGES
-- Replaces storing multi-megabyte base64 strings inside PostgreSQL tables.
-- =========================================================================

-- 1. Create public 'portfolio' bucket (max 10 MB per image, standard web image formats)
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'portfolio',
  'portfolio',
  true,
  10485760,
  ARRAY['image/jpeg', 'image/jpg', 'image/png', 'image/webp', 'image/gif']
)
ON CONFLICT (id) DO UPDATE SET
  public = true,
  file_size_limit = 10485760,
  allowed_mime_types = ARRAY['image/jpeg', 'image/jpg', 'image/png', 'image/webp', 'image/gif'];

-- 2. Configure Row Level Security (RLS) Policies on storage.objects
DROP POLICY IF EXISTS "Public read portfolio images" ON storage.objects;
DROP POLICY IF EXISTS "Admin insert portfolio images" ON storage.objects;
DROP POLICY IF EXISTS "Admin update portfolio images" ON storage.objects;
DROP POLICY IF EXISTS "Admin delete portfolio images" ON storage.objects;

-- Anyone visiting the website can view portfolio images
CREATE POLICY "Public read portfolio images"
  ON storage.objects FOR SELECT
  TO public
  USING (bucket_id = 'portfolio');

-- Only authenticated administrators can upload, update, or delete images
CREATE POLICY "Admin insert portfolio images"
  ON storage.objects FOR INSERT
  TO authenticated
  WITH CHECK (bucket_id = 'portfolio');

CREATE POLICY "Admin update portfolio images"
  ON storage.objects FOR UPDATE
  TO authenticated
  USING (bucket_id = 'portfolio')
  WITH CHECK (bucket_id = 'portfolio');

CREATE POLICY "Admin delete portfolio images"
  ON storage.objects FOR DELETE
  TO authenticated
  USING (bucket_id = 'portfolio');
