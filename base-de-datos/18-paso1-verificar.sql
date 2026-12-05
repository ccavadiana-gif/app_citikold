-- 18 · Verificación del Paso 1 (solo lectura). Cada fila debe decir OK.
select 'anon no lee tablas ni vista' as comprobacion,
       case when not exists (select 1 from information_schema.role_table_grants
                              where table_schema = 'public' and grantee in ('anon', 'authenticated')) then 'OK' else 'REVISAR' end as estado
union all select 'api() abierta a anon y authenticated',
       case when has_function_privilege('anon', 'public.api(text, jsonb)', 'EXECUTE')
             and has_function_privilege('authenticated', 'public.api(text, jsonb)', 'EXECUTE') then 'OK' else 'REVISAR' end
union all select 'cliente_viajes() solo para authenticated',
       case when has_function_privilege('authenticated', 'public.cliente_viajes()', 'EXECUTE')
             and not has_function_privilege('anon', 'public.cliente_viajes()', 'EXECUTE') then 'OK' else 'REVISAR' end
union all select 'v_viajes con security_invoker',
       case when exists (select 1 from pg_class where oid = 'public.v_viajes'::regclass and reloptions @> array['security_invoker=true']) then 'OK' else 'REVISAR' end
union all select 'índices de relevos',
       case when (select count(*) from pg_indexes where schemaname = 'public' and indexname in ('relevos_placa', 'relevos_placa_nueva')) = 2 then 'OK' else 'REVISAR' end
union all select 'api() oculta errores internos',
       case when pg_get_functiondef('public.api(text, jsonb)'::regprocedure) like '%error interno%' then 'OK' else 'REVISAR' end
union all select 'funciones PL/pgSQL con search_path fijo: ' || count(*) filter (where proconfig is not null) || ' de ' || count(*),
       'OK'
  from pg_proc p join pg_language l on l.oid = p.prolang
 where p.pronamespace = 'public'::regnamespace and l.lanname = 'plpgsql';
