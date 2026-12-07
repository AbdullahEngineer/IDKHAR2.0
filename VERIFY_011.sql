BEGIN READ ONLY;
SELECT c.relname AS table_name, c.relrowsecurity AS rls_enabled,
 (SELECT count(*) FROM pg_policies p WHERE p.schemaname='public' AND p.tablename=c.relname) AS policies,
 has_table_privilege('anon',c.oid,'SELECT') AS anon_read,
 has_table_privilege('authenticated',c.oid,'INSERT') AS authenticated_insert
FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname='public' AND c.relname='bank_message_imports';
ROLLBACK;
