-- Rollback de 39 · Calendario del chofer: quita el caso de api_core y la función.
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure);
        l text := E'  when ''api_calendarioChofer'' then perform chk(a ->> 0, a ->> 1); return f_calendario_chofer(a ->> 0);\n';
begin
  if d like '%api_calendarioChofer%' then
    execute replace(d, l, '');
  end if;
end $$;
drop function if exists f_calendario_chofer(text);
