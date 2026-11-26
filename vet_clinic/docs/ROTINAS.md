# Documentação das rotinas

Teste via `psql -d vet_clinic`. (Os exemplos usam os dados do seed.)

## Triggers

### 1. `trg_consulta_conflito` → `trg_valida_conflito_horario()`
- **Finalidade:** impedir que um veterinário tenha duas consultas sobrepostas (slot de 30 min).
- **Regra:** BEFORE INSERT/UPDATE em `consulta`; ignora consultas CANCELADAS; usa `pg_advisory_xact_lock` para evitar corrida entre agendamentos simultâneos.
- **Verificação:**
```sql
INSERT INTO consulta (animal_id, veterinario_id, data_hora, motivo, valor_consulta)
VALUES (3, 1, date_trunc('day', now()) + INTERVAL '1 day 10 hours 15 minutes', 'teste', 120);
-- ERRO: Conflito de horário ...
```

### 2. `trg_receita_after_insert` → `trg_receita_historico()`
- **Finalidade:** manter automaticamente o histórico médico do animal.
- **Regra:** AFTER INSERT em `receita` grava em `historico_medico` o medicamento, posologia e duração.
- **Verificação:** `SELECT * FROM historico_medico;` mostra a linha da receita seed; novas receitas criam novas linhas.

## Stored procedures

### 1. `agendar_consulta(animal, veterinario, data_hora, motivo, INOUT consulta_id)`
- **Finalidade:** criar consulta validando animal, veterinário, data futura e horário de funcionamento (08:00–17:30); copia o valor da consulta do veterinário.
- **Verificação:**
```sql
CALL agendar_consulta(3, 2, date_trunc('day', now()) + INTERVAL '2 days 14 hours', 'Alergia', NULL);
CALL agendar_consulta(3, 2, now() - INTERVAL '1 day', 'passado', NULL);   -- erro: data futura
```

### 2. `finalizar_atendimento(consulta, diagnostico, procedimentos jsonb, receitas jsonb)`
- **Finalidade:** encerrar o atendimento de forma atômica: registra procedimentos (congelando o valor unitário), cria receitas (dispara trigger 2) e marca a consulta como REALIZADA.
- **Regras:** só finaliza consultas AGENDADAS; diagnóstico obrigatório; qualquer erro desfaz tudo.
- **Verificação:**
```sql
CALL finalizar_atendimento(2, 'Saudável',
  '[{"procedimento_id":1,"quantidade":1}]',
  '[{"medicamento_id":2,"posologia":"5 gotas 8/8h","duracao_dias":3}]');
SELECT status FROM consulta WHERE id = 2;           -- REALIZADA
CALL finalizar_atendimento(2, 'x', '[]', '[]');     -- erro: já realizada
```

## Functions

### 1. `valor_total_consulta(consulta_id) RETURNS NUMERIC`
- **Finalidade:** valor da consulta + Σ(quantidade × valor_unitario) dos procedimentos.
- **Verificação:** `SELECT valor_total_consulta(1);` → 165.00 (120 + 45).

### 2. `historico_completo_animal(animal_id) RETURNS TABLE(...)`
- **Finalidade:** uma linha por consulta do animal, com veterinário, diagnóstico, procedimentos e medicamentos agregados.
- **Verificação:** `SELECT * FROM historico_completo_animal(1);`
