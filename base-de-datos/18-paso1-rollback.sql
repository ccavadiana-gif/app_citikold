-- =====================================================================
-- 18 · ROLLBACK del Paso 1: deja los permisos, índices y api() como estaban antes
-- ---------------------------------------------------------------------
-- Úsalo solo si algo falla después de ejecutar 18-paso1-seguridad.sql.
-- Una sola transacción; se puede ejecutar más de una vez.
-- =====================================================================
begin;

-- 1. Permisos como estaban (20 tablas + v_viajes + 3 secuencias; las otras 3 tablas nunca tuvieron) ---
do $$
declare t text;
begin
  foreach t in array array['accesos','auditoria','cambios_placa','choferes','config','facturacion','facturas','intentos',
    'jornadas','log_errores','mantenimiento','paradas','placas','programacion','puente_pendientes','relevos',
    'res_proveedor','res_semana','tpg_reporte','viajes','v_viajes'] loop
    execute format('grant all on table public.%I to anon, authenticated', t);
  end loop;
end $$;
grant all on all sequences in schema public to anon, authenticated;
grant execute on function public.placas_estado_sync() to public, anon, authenticated;
grant execute on function public.semana_chofer(text)  to public, anon, authenticated;

alter default privileges for role postgres in schema public grant all on tables    to anon, authenticated;
alter default privileges for role postgres in schema public grant all on sequences to anon, authenticated;
alter default privileges for role postgres in schema public grant all on functions to anon, authenticated;

alter view public.v_viajes reset (security_invoker);

-- 2. search_path: quitar el que puso el Paso 1 (solo el mismo conjunto de funciones) --------------------
do $$
declare f record;
begin
  for f in
    select p.oid::regprocedure as sig
      from pg_proc p join pg_language l on l.oid = p.prolang
     where p.pronamespace = 'public'::regnamespace and p.prokind = 'f' and l.lanname = 'plpgsql'
       and p.provolatile <> 'i' and p.proname not in ('api', 'cliente_viajes')
       and p.proconfig = array['search_path=public, extensions']
  loop
    execute format('alter function %s reset search_path', f.sig);
  end loop;
end $$;

-- 3. Índices -------------------------------------------------------------------------------------
drop index if exists public.relevos_placa;
drop index if exists public.relevos_placa_nueva;

-- 4. api() tal como estaba ------------------------------------------------------------------------
create or replace function api(fn text, args jsonb default '[]'::jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare r jsonb; msg text; det text;
begin
  begin
    r := api_core(fn, coalesce(args, '[]'::jsonb));
    return jsonb_build_object('ok', r);
  exception when others then
    get stacked diagnostics msg = message_text, det = pg_exception_detail;
    if det like 'fallo:%' then    -- PIN equivocado: se cuenta el intento aunque lo demás se deshaga
      perform fallo(substr(det, 7));
      if substr(det, 7) like 'adm\_%' then perform fallo('admG'); end if;
    end if;
    if sqlstate <> 'P0001' then
      insert into log_errores (quien, funcion, mensaje) values ('servidor', left(fn, 60), left(sqlstate || ' ' || msg, 300));
    end if;
    return jsonb_build_object('error', msg);
  end;
end $$;
grant execute on function public.api(text, jsonb) to anon, authenticated;

commit;
notify pgrst, 'reload schema';

select 'Rollback del Paso 1 aplicado' as resultado;
