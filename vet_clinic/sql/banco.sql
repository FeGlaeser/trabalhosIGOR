-- =====================================================================
-- Clínica Veterinária — script completo (PostgreSQL 13+)
-- Uso:  createdb vet_clinic && psql -d vet_clinic -f sql/banco.sql
-- =====================================================================
DROP TABLE IF EXISTS historico_medico, receita, consulta_procedimento, consulta,
                     medicamento, procedimento, veterinario, animal, cliente CASCADE;

-- ---------------------------- TABELAS --------------------------------
CREATE TABLE cliente (
    id        SERIAL PRIMARY KEY,
    nome      VARCHAR(100) NOT NULL,
    cpf       CHAR(11)     NOT NULL UNIQUE CHECK (cpf ~ '^[0-9]{11}$'),
    telefone  VARCHAR(20)  NOT NULL,
    email     VARCHAR(100)
);

CREATE TABLE animal (
    id               SERIAL PRIMARY KEY,
    cliente_id       INT          NOT NULL REFERENCES cliente(id) ON DELETE RESTRICT,
    nome             VARCHAR(60)  NOT NULL,
    especie          VARCHAR(40)  NOT NULL,
    raca             VARCHAR(60),
    data_nascimento  DATE CHECK (data_nascimento <= CURRENT_DATE),
    peso_kg          NUMERIC(6,2) CHECK (peso_kg > 0)
);

CREATE TABLE veterinario (
    id             SERIAL PRIMARY KEY,
    nome           VARCHAR(100) NOT NULL,
    crmv           VARCHAR(20)  NOT NULL UNIQUE,
    especialidade  VARCHAR(60)  NOT NULL,
    valor_consulta NUMERIC(10,2) NOT NULL CHECK (valor_consulta >= 0)
);

CREATE TABLE procedimento (
    id     SERIAL PRIMARY KEY,
    nome   VARCHAR(80)   NOT NULL UNIQUE,
    valor  NUMERIC(10,2) NOT NULL CHECK (valor >= 0)
);

CREATE TABLE medicamento (
    id            SERIAL PRIMARY KEY,
    nome          VARCHAR(80) NOT NULL UNIQUE,
    apresentacao  VARCHAR(60) NOT NULL
);

CREATE TABLE consulta (
    id              SERIAL PRIMARY KEY,
    animal_id       INT NOT NULL REFERENCES animal(id)       ON DELETE RESTRICT,
    veterinario_id  INT NOT NULL REFERENCES veterinario(id)  ON DELETE RESTRICT,
    data_hora       TIMESTAMP NOT NULL,
    motivo          VARCHAR(200) NOT NULL,
    diagnostico     TEXT,
    status          VARCHAR(10) NOT NULL DEFAULT 'AGENDADA'
                    CHECK (status IN ('AGENDADA','REALIZADA','CANCELADA')),
    valor_consulta  NUMERIC(10,2) NOT NULL CHECK (valor_consulta >= 0)
);
CREATE INDEX idx_consulta_vet_data ON consulta (veterinario_id, data_hora);

CREATE TABLE consulta_procedimento (
    consulta_id      INT NOT NULL REFERENCES consulta(id) ON DELETE CASCADE,
    procedimento_id  INT NOT NULL REFERENCES procedimento(id),
    quantidade       INT NOT NULL CHECK (quantidade > 0),
    valor_unitario   NUMERIC(10,2) NOT NULL CHECK (valor_unitario >= 0),
    PRIMARY KEY (consulta_id, procedimento_id)
);

CREATE TABLE receita (
    id              SERIAL PRIMARY KEY,
    consulta_id     INT NOT NULL REFERENCES consulta(id) ON DELETE CASCADE,
    medicamento_id  INT NOT NULL REFERENCES medicamento(id),
    posologia       VARCHAR(200) NOT NULL,
    duracao_dias    INT NOT NULL CHECK (duracao_dias > 0)
);

CREATE TABLE historico_medico (
    id             SERIAL PRIMARY KEY,
    animal_id      INT NOT NULL REFERENCES animal(id) ON DELETE CASCADE,
    consulta_id    INT REFERENCES consulta(id) ON DELETE SET NULL,
    receita_id     INT REFERENCES receita(id)  ON DELETE SET NULL,
    descricao      TEXT NOT NULL,
    registrado_em  TIMESTAMP NOT NULL DEFAULT now()
);

-- ---------------------------- TRIGGERS -------------------------------
-- TRIGGER 1: impede dois atendimentos sobrepostos (slot de 30 min) para o mesmo veterinário
CREATE OR REPLACE FUNCTION trg_valida_conflito_horario() RETURNS trigger AS $$
BEGIN
    IF NEW.status = 'CANCELADA' THEN
        RETURN NEW;
    END IF;

    -- serializa agendamentos concorrentes do mesmo veterinário
    PERFORM pg_advisory_xact_lock(NEW.veterinario_id);

    IF EXISTS (
        SELECT 1 FROM consulta c
        WHERE c.veterinario_id = NEW.veterinario_id
          AND c.status <> 'CANCELADA'
          AND c.id IS DISTINCT FROM NEW.id
          AND c.data_hora < NEW.data_hora + INTERVAL '30 minutes'
          AND c.data_hora + INTERVAL '30 minutes' > NEW.data_hora
    ) THEN
        RAISE EXCEPTION 'Conflito de horário: o veterinário já possui consulta próxima a %',
                        to_char(NEW.data_hora, 'DD/MM/YYYY HH24:MI');
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_consulta_conflito
BEFORE INSERT OR UPDATE OF data_hora, veterinario_id, status ON consulta
FOR EACH ROW EXECUTE FUNCTION trg_valida_conflito_horario();

-- TRIGGER 2: ao cadastrar receita, registra automaticamente no histórico médico do animal
CREATE OR REPLACE FUNCTION trg_receita_historico() RETURNS trigger AS $$
DECLARE
    v_animal INT;
    v_med    TEXT;
BEGIN
    SELECT animal_id INTO v_animal FROM consulta WHERE id = NEW.consulta_id;
    SELECT nome || ' (' || apresentacao || ')' INTO v_med FROM medicamento WHERE id = NEW.medicamento_id;

    INSERT INTO historico_medico (animal_id, consulta_id, receita_id, descricao)
    VALUES (v_animal, NEW.consulta_id, NEW.id,
            format('Receitado %s — %s por %s dia(s).', v_med, NEW.posologia, NEW.duracao_dias));
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_receita_after_insert
AFTER INSERT ON receita
FOR EACH ROW EXECUTE FUNCTION trg_receita_historico();

-- ------------------------- STORED PROCEDURES -------------------------
-- PROCEDURE 1: agenda consulta (valida dados e horário; o trigger valida conflito)
CREATE OR REPLACE PROCEDURE agendar_consulta(
    p_animal_id INT, p_veterinario_id INT, p_data_hora TIMESTAMP, p_motivo VARCHAR,
    INOUT p_consulta_id INT DEFAULT NULL)
LANGUAGE plpgsql AS $$
DECLARE
    v_valor NUMERIC(10,2);
BEGIN
    IF NOT EXISTS (SELECT 1 FROM animal WHERE id = p_animal_id) THEN
        RAISE EXCEPTION 'Animal % não encontrado', p_animal_id;
    END IF;

    SELECT valor_consulta INTO v_valor FROM veterinario WHERE id = p_veterinario_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Veterinário % não encontrado', p_veterinario_id;
    END IF;

    IF p_data_hora <= now() THEN
        RAISE EXCEPTION 'A consulta deve ser agendada para uma data futura';
    END IF;

    IF p_data_hora::time < TIME '08:00' OR p_data_hora::time > TIME '17:30' THEN
        RAISE EXCEPTION 'Fora do horário de funcionamento (08:00 às 18:00)';
    END IF;

    INSERT INTO consulta (animal_id, veterinario_id, data_hora, motivo, valor_consulta)
    VALUES (p_animal_id, p_veterinario_id, p_data_hora, p_motivo, v_valor)
    RETURNING id INTO p_consulta_id;
END;
$$;

-- PROCEDURE 2: finaliza atendimento (procedimentos + receitas + status) de forma atômica
-- p_procedimentos: [{"procedimento_id":1,"quantidade":2}]
-- p_receitas:      [{"medicamento_id":1,"posologia":"1 cp 12/12h","duracao_dias":7}]
CREATE OR REPLACE PROCEDURE finalizar_atendimento(
    p_consulta_id INT, p_diagnostico TEXT, p_procedimentos JSONB, p_receitas JSONB)
LANGUAGE plpgsql AS $$
DECLARE
    v_status VARCHAR;
    item     JSONB;
BEGIN
    SELECT status INTO v_status FROM consulta WHERE id = p_consulta_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Consulta % não encontrada', p_consulta_id;
    END IF;
    IF v_status <> 'AGENDADA' THEN
        RAISE EXCEPTION 'Consulta % está %, só é possível finalizar consultas AGENDADAS', p_consulta_id, v_status;
    END IF;
    IF coalesce(trim(p_diagnostico), '') = '' THEN
        RAISE EXCEPTION 'O diagnóstico é obrigatório';
    END IF;

    FOR item IN SELECT * FROM jsonb_array_elements(coalesce(p_procedimentos, '[]'::jsonb)) LOOP
        INSERT INTO consulta_procedimento (consulta_id, procedimento_id, quantidade, valor_unitario)
        SELECT p_consulta_id, p.id, (item->>'quantidade')::int, p.valor
        FROM procedimento p WHERE p.id = (item->>'procedimento_id')::int;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Procedimento % não encontrado', item->>'procedimento_id';
        END IF;
    END LOOP;

    FOR item IN SELECT * FROM jsonb_array_elements(coalesce(p_receitas, '[]'::jsonb)) LOOP
        INSERT INTO receita (consulta_id, medicamento_id, posologia, duracao_dias)
        VALUES (p_consulta_id, (item->>'medicamento_id')::int,
                item->>'posologia', (item->>'duracao_dias')::int);   -- dispara a trigger 2
    END LOOP;

    UPDATE consulta SET status = 'REALIZADA', diagnostico = p_diagnostico WHERE id = p_consulta_id;
END;
$$;

-- ------------------------------ FUNCTIONS -----------------------------
-- FUNCTION 1: valor total = consulta + procedimentos
CREATE OR REPLACE FUNCTION valor_total_consulta(p_consulta_id INT) RETURNS NUMERIC AS $$
    SELECT c.valor_consulta + coalesce(
               (SELECT sum(cp.quantidade * cp.valor_unitario)
                FROM consulta_procedimento cp WHERE cp.consulta_id = c.id), 0)
    FROM consulta c WHERE c.id = p_consulta_id;
$$ LANGUAGE sql STABLE;

-- FUNCTION 2: histórico completo do animal (uma linha por consulta)
CREATE OR REPLACE FUNCTION historico_completo_animal(p_animal_id INT)
RETURNS TABLE (consulta_id INT, data_hora TIMESTAMP, veterinario VARCHAR, status VARCHAR,
               motivo VARCHAR, diagnostico TEXT, procedimentos TEXT, medicamentos TEXT) AS $$
    SELECT c.id, c.data_hora, v.nome, c.status, c.motivo, c.diagnostico,
           (SELECT string_agg(p.nome || ' x' || cp.quantidade, ', ' ORDER BY p.nome)
              FROM consulta_procedimento cp JOIN procedimento p ON p.id = cp.procedimento_id
             WHERE cp.consulta_id = c.id),
           (SELECT string_agg(m.nome || ' (' || r.posologia || ', ' || r.duracao_dias || 'd)', '; ' ORDER BY m.nome)
              FROM receita r JOIN medicamento m ON m.id = r.medicamento_id
             WHERE r.consulta_id = c.id)
    FROM consulta c JOIN veterinario v ON v.id = c.veterinario_id
    WHERE c.animal_id = p_animal_id
    ORDER BY c.data_hora DESC;
$$ LANGUAGE sql STABLE;

-- ------------------------------- DADOS --------------------------------
INSERT INTO cliente (nome, cpf, telefone, email) VALUES
 ('Maria Souza', '11111111111', '(84) 99999-0001', 'maria@email.com'),
 ('João Lima',   '22222222222', '(84) 99999-0002', NULL);

INSERT INTO animal (cliente_id, nome, especie, raca, data_nascimento, peso_kg) VALUES
 (1, 'Thor',  'Cão',  'Labrador', '2020-03-10', 30.50),
 (1, 'Mia',   'Gato', 'Siamês',   '2022-07-01',  4.20),
 (2, 'Bobby', 'Cão',  'Poodle',   '2019-11-20',  7.80);

INSERT INTO veterinario (nome, crmv, especialidade, valor_consulta) VALUES
 ('Dra. Ana Ribeiro',  'CRMV-RN 1234', 'Clínica geral', 120.00),
 ('Dr. Carlos Mendes', 'CRMV-RN 5678', 'Dermatologia',  180.00);

INSERT INTO procedimento (nome, valor) VALUES
 ('Vacina antirrábica', 60.00), ('Exame de sangue', 90.00),
 ('Limpeza de ouvido', 45.00),  ('Raio-X', 150.00);

INSERT INTO medicamento (nome, apresentacao) VALUES
 ('Amoxicilina', 'Comprimido 250mg'), ('Dipirona', 'Gotas 500mg/mL'),
 ('Prednisolona', 'Comprimido 5mg'),  ('Otomax', 'Pomada otológica');

-- consulta já realizada (histórico) + agendada para amanhã às 10h
INSERT INTO consulta (animal_id, veterinario_id, data_hora, motivo, diagnostico, status, valor_consulta)
VALUES (1, 1, now() - INTERVAL '30 days', 'Coceira intensa', 'Dermatite alérgica', 'REALIZADA', 120.00);
INSERT INTO consulta_procedimento VALUES (1, 3, 1, 45.00);
INSERT INTO receita (consulta_id, medicamento_id, posologia, duracao_dias) VALUES (1, 3, '1 comprimido a cada 12h', 7);

INSERT INTO consulta (animal_id, veterinario_id, data_hora, motivo, valor_consulta)
VALUES (2, 1, date_trunc('day', now()) + INTERVAL '1 day 10 hours', 'Check-up anual', 120.00);
