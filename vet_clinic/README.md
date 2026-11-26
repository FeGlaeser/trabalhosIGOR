# Clínica Veterinária — PBD (PostgreSQL + Flask)

**Integrantes:** Fernando Glaeser // Fantasma

## Descrição
Sistema para gestão de uma clínica veterinária: cadastro de clientes e animais, agendamento de
consultas, atendimento (procedimentos e receitas) e histórico médico. As regras de negócio ficam
no banco (2 triggers, 2 stored procedures, 2 functions em PL/pgSQL); a aplicação web apenas as invoca.

## Tecnologias
PostgreSQL 13+ · Python 3.10+ · Flask · Jinja · psycopg2 · HTML/CSS

## Modelo
`cliente 1—N animal 1—N consulta N—1 veterinario` ·
`consulta N—N procedimento` (via `consulta_procedimento`) ·
`consulta 1—N receita N—1 medicamento` · `animal 1—N historico_medico` (preenchido por trigger).

## Como executar
```bash
# 1) Banco
createdb vet_clinic
psql -d vet_clinic -f sql/banco.sql

# 2) Ambiente Python
python -m venv .venv
source .venv/bin/activate        # Windows: .venv\Scripts\activate
pip install -r requirements.txt

# 3) Configuração (opcional; padrão: postgres/postgres em localhost)
export DATABASE_URL="dbname=vet_clinic user=SEU_USER password=SUA_SENHA host=localhost port=5432"

# 4) Rodar
python app.py     # http://127.0.0.1:5000
```

## Roteiro de demonstração
1. **Agendar** consulta para amanhã às 10:00 com a Dra. Ana → erro de conflito (trigger 1; já existe uma seed nesse horário).
2. Agendar em outro horário → sucesso (procedure 1).
3. **Consultas → Atender**: marcar procedimentos e receitar medicamento → procedure 2 + trigger 2.
4. **Consultas**: coluna Total usa a function `valor_total_consulta`.
5. **Animais → Histórico**: function `historico_completo_animal` + registros gerados pela trigger.

Documentação detalhada das rotinas: `docs/ROTINAS.md`.
