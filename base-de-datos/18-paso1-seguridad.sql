-- =====================================================================
-- 18 · Paso 1 de la auditoría: cerrar permisos, índices y errores internos
-- ---------------------------------------------------------------------
-- Qué hace (todo en una sola transacción: si algo falla, no se aplica nada):
--   A3  Quita a los roles públicos (anon, authenticated) los permisos directos sobre tablas, vista,
--       secuencias y funciones. Solo quedan abiertas api() y cliente_viajes(), como hasta ahora.
--       La vista v_viajes pasa a security_invoker y los permisos futuros nacen cerrados.
--   A3  Fija search_path en las funciones de PL/pgSQL (menos las inmutables; ver nota).
--   M3  Índices en relevos(placa) y relevos(placa_nueva).
--   M4  api() ya no devuelve mensajes internos de la base: muestra un aviso general con una
--       referencia (ref N) y deja el detalle solo en log_errores.
-- Se puede ejecutar más de una vez. Para deshacerlo: 18-paso1-rollback.sql
-- =====================================================================
begin;

-- 1. Permisos -----------------------------------------------------------
revoke all on all tables    in schema public from anon, authenticated;
revoke all on all sequences in schema public from anon, authenticated;
revoke all on all functions in schema public from public, anon, authenticated;
grant execute on function public.api(text, jsonb) to anon, authenticated;
grant execute on function public.cliente_viajes() to authenticated;

-- Lo que se cree desde ahora en public nace cerrado (cada archivo SQL ya da sus grants explícitos).
alter default privileges for role postgres in schema public revoke all on tables    from anon, authenticated;
alter default privileges for role postgres in schema public revoke all on sequences from anon, authenticated;
alter default privileges for role postgres in schema public revoke all on functions from public, anon, authenticated;

-- La vista consulta con los permisos de quien la llama, no con los del dueño.
alter view public.v_viajes set (security_invoker = true);

-- 2. search_path fijo en funciones PL/pgSQL --------------------------------
-- Se dejan fuera las funciones SQL (perderían el «inlining», o sea velocidad) y las inmutables
-- que se llaman miles de veces en la conciliación (cc_dist, cont_ok). Ninguna es ejecutable desde fuera.
do $$
declare f record;
begin
  for f in
    select p.oid::regprocedure as sig
      from pg_proc p join pg_language l on l.oid = p.prolang
     where p.pronamespace = 'public'::regnamespace and p.prokind = 'f' and l.lanname = 'plpgsql'
       and p.provolatile <> 'i' and p.proconfig is null
  loop
    execute format('alter function %s set search_path = public, extensions', f.sig);
  end loop;
end $$;

-- 3. Índices -----------------------------------------------------------------
create index if not exists relevos_placa       on public.relevos (placa);
create index if not exists relevos_placa_nueva on public.relevos (placa_nueva);

-- 4. api(): errores inesperados sin detalles internos --------------------------
-- Los mensajes propios de la app (los que salen de e()) se muestran igual que antes.
-- Cualquier otro error (SQL, conversiones, tiempo agotado...) devuelve un aviso general con
-- número de referencia; el detalle queda en log_errores (máx. 200 registros cada 10 minutos).
create or replace function api(fn text, args jsonb default '[]'::jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare r jsonb; msg text; det text; ctx text; st text; lid bigint;
begin
  begin
    r := api_core(fn, coalesce(args, '[]'::jsonb));
    return jsonb_build_object('ok', r);
  exception when others then
    st := sqlstate;
    get stacked diagnostics msg = message_text, det = pg_exception_detail, ctx = pg_exception_context;
    if det like 'fallo:%' then    -- PIN equivocado: se cuenta el intento aunque lo demás se deshaga
      perform fallo(substr(det, 7));
      if substr(det, 7) like 'adm\_%' then perform fallo('admG'); end if;
    end if;
    if st = 'P0001' then
      return jsonb_build_object('error', msg);
    end if;
    if (select count(*) from log_errores where fecha > now() - interval '10 minutes') < 200 then
      insert into log_errores (quien, funcion, mensaje)
      values ('servidor', left(fn, 60), left(st || ' ' || msg || ' | ' || coalesce(ctx, ''), 600))
      returning id into lid;
    end if;
    return jsonb_build_object('error', 'Ocurrió un error interno. Avisa a Citikold' ||
                              case when lid is not null then ' (ref ' || lid || ')' else '' end || '.');
  end;
end $$;
grant execute on function public.api(text, jsonb) to anon, authenticated;

-- 5. Comprobación: si algo no quedó como debe, se cancela todo ----------------
do $$
declare t text;
begin
  foreach t in array array['viajes','choferes','accesos','config','tpg_reporte','v_viajes'] loop
    if has_table_privilege('anon', 'public.' || t, 'SELECT') or has_table_privilege('authenticated', 'public.' || t, 'SELECT') then
      raise exception 'Paso 1 cancelado: anon o authenticated aún pueden leer %', t;
    end if;
  end loop;
  if not has_function_privilege('anon', 'public.api(text, jsonb)', 'EXECUTE')
     or not has_function_privilege('authenticated', 'public.api(text, jsonb)', 'EXECUTE')
     or not has_function_privilege('authenticated', 'public.cliente_viajes()', 'EXECUTE') then
    raise exception 'Paso 1 cancelado: faltan permisos de api() o cliente_viajes()';
  end if;
  if has_function_privilege('anon', 'public.cliente_viajes()', 'EXECUTE')
     or has_function_privilege('anon', 'public.semana_chofer(text)', 'EXECUTE') then
    raise exception 'Paso 1 cancelado: anon aún ejecuta funciones internas';
  end if;
  if not exists (select 1 from pg_class where oid = 'public.v_viajes'::regclass and reloptions @> array['security_invoker=true']) then
    raise exception 'Paso 1 cancelado: v_viajes sin security_invoker';
  end if;
end $$;

commit;
notify pgrst, 'reload schema';

select 'Paso 1 aplicado' as resultado;
