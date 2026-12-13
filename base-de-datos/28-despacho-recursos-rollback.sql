-- Revierte 28: despacho vuelve a no usar Recursos (solo administrador).
do $$
declare d text := pg_get_functiondef('public.auth(text,text)'::regprocedure);
begin
  execute replace(d, E'''estadisticas'',''recursos''', E'''estadisticas''');
end $$;
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure); f text;
begin
  foreach f in array array['api_saveItem','api_deleteItem','api_placasLote','api_placaEstado','api_choferSituacion'] loop
    d := replace(d, 'when ''' || f || ''' then perform auth(a ->> 0, ''recursos''); ', 'when ''' || f || ''' then perform auth(a ->> 0); ');
  end loop;
  execute d;
end $$;
