-- Finalizar jornada desde la app del chofer: solo registra la hora de fin (no es obligatorio ni bloquea nada).
-- Los relevos / entrega de unidad siguen en standby.
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure); m text := E'  when ''api_relevoRecibir'' then';
begin
  if d like '%api_jornadaFinalizar%' then return; end if;
  if (length(d) - length(replace(d, m, ''))) <> length(m) then raise exception 'marcador no único'; end if;
  d := replace(d, m, E'  when ''api_jornadaFinalizar'' then\n'
    || E'    perform chk(a ->> 0, a ->> 1);\n'
    || E'    if (jornada_activa(a ->> 0)).id is not null then perform f_jornada_cerrar((jornada_activa(a ->> 0)).id); end if;\n'
    || E'    return driver_state(a ->> 0);\n' || m);
  execute d;
end $$;
