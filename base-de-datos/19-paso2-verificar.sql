-- 19 · Verificación del Paso 2 (solo lectura). Cada fila debe decir OK.
select 'tablas dispositivos y rescate cerradas al público' as comprobacion,
       case when to_regclass('public.dispositivos') is not null and to_regclass('public.rescate') is not null
             and not has_table_privilege('anon', 'public.dispositivos', 'SELECT') and not has_table_privilege('authenticated', 'public.rescate', 'SELECT')
            then 'OK' else 'REVISAR' end as estado
union all select 'funciones de rescate no ejecutables desde afuera',
       case when not has_function_privilege('anon', 'public.f_rescate(jsonb)', 'EXECUTE')
             and not has_function_privilege('anon', 'public.rescate_nuevo()', 'EXECUTE')
             and not has_function_privilege('authenticated', 'public.rescate_nuevo()', 'EXECUTE') then 'OK' else 'REVISAR' end
union all select 'api() atiende api_rescate y mantiene errores ocultos',
       case when pg_get_functiondef('public.api(text, jsonb)'::regprocedure) like '%api_rescate%'
             and pg_get_functiondef('public.api(text, jsonb)'::regprocedure) like '%error interno%' then 'OK' else 'REVISAR' end
union all select 'chk() y acceso() usan dispositivos',
       case when pg_get_functiondef('public.chk(text, text)'::regprocedure) like '%dispositivos%'
             and pg_get_functiondef('public.acceso(text)'::regprocedure) like '%dispositivos%' then 'OK' else 'REVISAR' end
union all select 'código de rescate creado',
       case when exists (select 1 from public.rescate where id = 1) then 'OK' else 'FALTA: ejecuta  select rescate_nuevo();' end
union all select 'api() sigue abierta a la app',
       case when has_function_privilege('anon', 'public.api(text, jsonb)', 'EXECUTE') then 'OK' else 'REVISAR' end;
