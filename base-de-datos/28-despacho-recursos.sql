-- 28 · El usuario de despacho (los 2 asistentes) puede usar Recursos: Placas y Choferes (ver, agregar, editar, eliminar,
-- cambiar estado de la placa y situación del chofer), igual que el administrador.
-- Agrega el permiso 'recursos' al rol despacho en auth() y lo exige en las 5 funciones del catálogo
-- (api_saveItem, api_deleteItem, api_placasLote, api_placaEstado, api_choferSituacion), que antes eran solo del administrador.
-- Jefatura, gerencia y mantenimiento NO lo reciben. Idempotente.
do $$
declare d text := pg_get_functiondef('public.auth(text,text)'::regprocedure); viejo text := E'''estadisticas'']';
begin
  if d like E'%''estadisticas'',''recursos''%' then return; end if;
  if (length(d) - length(replace(d, viejo, ''))) <> length(viejo) then raise exception 'marcador auth no único'; end if;
  execute replace(d, viejo, E'''estadisticas'',''recursos'']');
end $$;

do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure); f text; v text; n text;
begin
  foreach f in array array['api_saveItem','api_deleteItem','api_placasLote','api_placaEstado','api_choferSituacion'] loop
    v := 'when ''' || f || ''' then perform auth(a ->> 0); ';
    n := 'when ''' || f || ''' then perform auth(a ->> 0, ''recursos''); ';
    if position(n in d) > 0 then continue; end if;
    if (length(d) - length(replace(d, v, ''))) <> length(v) then raise exception 'marcador % no único', f; end if;
    d := replace(d, v, n);
  end loop;
  execute d;
end $$;
