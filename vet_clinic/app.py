import json
import os

import psycopg2
from flask import Flask, flash, redirect, render_template, request, url_for

from db import query

app = Flask(__name__)
app.secret_key = os.getenv("SECRET_KEY", "dev-key-troque-em-producao")


def tentar(sql, params, msg_ok):
    """Executa SQL e converte erros do PostgreSQL (RAISE EXCEPTION) em mensagens para o usuário."""
    try:
        query(sql, params)
        flash(msg_ok, "ok")
        return True
    except psycopg2.Error as e:
        flash(e.diag.message_primary or str(e), "erro")
        return False


@app.route("/")
def index():
    totais = query(
        """SELECT (SELECT count(*) FROM cliente) AS clientes,
                  (SELECT count(*) FROM animal) AS animais,
                  (SELECT count(*) FROM consulta WHERE status = 'AGENDADA') AS agendadas,
                  (SELECT count(*) FROM consulta WHERE status = 'REALIZADA') AS realizadas""",
        one=True,
    )
    return render_template("index.html", t=totais)


@app.route("/clientes", methods=["GET", "POST"])
def clientes():
    if request.method == "POST":
        f = request.form
        tentar(
            "INSERT INTO cliente (nome, cpf, telefone, email) VALUES (%s, %s, %s, %s)",
            (f["nome"], f["cpf"], f["telefone"], f["email"] or None),
            "Cliente cadastrado.",
        )
        return redirect(url_for("clientes"))
    return render_template("clientes.html", clientes=query("SELECT * FROM cliente ORDER BY nome"))


@app.route("/animais", methods=["GET", "POST"])
def animais():
    if request.method == "POST":
        f = request.form
        tentar(
            """INSERT INTO animal (cliente_id, nome, especie, raca, data_nascimento, peso_kg)
               VALUES (%s, %s, %s, %s, %s, %s)""",
            (f["cliente_id"], f["nome"], f["especie"], f["raca"] or None,
             f["data_nascimento"] or None, f["peso_kg"] or None),
            "Animal cadastrado.",
        )
        return redirect(url_for("animais"))
    lista = query(
        """SELECT a.*, c.nome AS tutor FROM animal a
           JOIN cliente c ON c.id = a.cliente_id ORDER BY a.nome"""
    )
    return render_template("animais.html", animais=lista, clientes=query("SELECT id, nome FROM cliente ORDER BY nome"))


@app.route("/consultas")
def consultas():
    lista = query(
        """SELECT c.id, c.data_hora, c.status, c.motivo, a.nome AS animal, v.nome AS veterinario,
                  valor_total_consulta(c.id) AS total
           FROM consulta c
           JOIN animal a ON a.id = c.animal_id
           JOIN veterinario v ON v.id = c.veterinario_id
           ORDER BY c.data_hora DESC"""
    )
    return render_template("consultas.html", consultas=lista)


@app.route("/consultas/agendar", methods=["GET", "POST"])
def agendar():
    if request.method == "POST":
        f = request.form
        try:
            r = query(
                "CALL agendar_consulta(%s::int, %s::int, %s::timestamp, %s, NULL)",
                (f["animal_id"], f["veterinario_id"], f["data_hora"], f["motivo"]),
                one=True,
            )
            flash(f"Consulta #{r['p_consulta_id']} agendada.", "ok")
            return redirect(url_for("consultas"))
        except psycopg2.Error as e:
            flash(e.diag.message_primary or str(e), "erro")
    return render_template(
        "agendar.html",
        animais=query("SELECT a.id, a.nome, c.nome AS tutor FROM animal a JOIN cliente c ON c.id = a.cliente_id ORDER BY a.nome"),
        vets=query("SELECT id, nome, especialidade, valor_consulta FROM veterinario ORDER BY nome"),
    )


@app.route("/consultas/<int:cid>/atendimento", methods=["GET", "POST"])
def atendimento(cid):
    consulta = query(
        """SELECT c.*, a.nome AS animal, v.nome AS veterinario FROM consulta c
           JOIN animal a ON a.id = c.animal_id JOIN veterinario v ON v.id = c.veterinario_id
           WHERE c.id = %s""",
        (cid,), one=True,
    )
    if consulta is None:
        flash("Consulta não encontrada.", "erro")
        return redirect(url_for("consultas"))

    if request.method == "POST":
        f = request.form
        procs = [{"procedimento_id": int(p), "quantidade": int(f.get(f"qtd_{p}") or 1)}
                 for p in f.getlist("proc")]
        receitas = [{"medicamento_id": int(m), "posologia": pos, "duracao_dias": int(d or 1)}
                    for m, pos, d in zip(f.getlist("med_id"), f.getlist("posologia"), f.getlist("dias"))
                    if m]
        if tentar("CALL finalizar_atendimento(%s, %s, %s::jsonb, %s::jsonb)",
                  (cid, f["diagnostico"], json.dumps(procs), json.dumps(receitas)),
                  "Atendimento finalizado."):
            return redirect(url_for("consultas"))

    return render_template(
        "atendimento.html", c=consulta,
        procedimentos=query("SELECT * FROM procedimento ORDER BY nome"),
        medicamentos=query("SELECT * FROM medicamento ORDER BY nome"),
    )


@app.route("/consultas/<int:cid>/cancelar", methods=["POST"])
def cancelar(cid):
    tentar("UPDATE consulta SET status = 'CANCELADA' WHERE id = %s AND status = 'AGENDADA'",
           (cid,), "Consulta cancelada (se estava agendada).")
    return redirect(url_for("consultas"))


@app.route("/animais/<int:aid>/historico")
def historico(aid):
    animal = query("SELECT a.*, c.nome AS tutor FROM animal a JOIN cliente c ON c.id = a.cliente_id WHERE a.id = %s",
                   (aid,), one=True)
    if animal is None:
        flash("Animal não encontrado.", "erro")
        return redirect(url_for("animais"))
    return render_template(
        "historico.html", a=animal,
        consultas=query("SELECT * FROM historico_completo_animal(%s)", (aid,)),
        registros=query("SELECT * FROM historico_medico WHERE animal_id = %s ORDER BY registrado_em DESC", (aid,)),
    )


if __name__ == "__main__":
    app.run(debug=True)
