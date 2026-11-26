import os
import psycopg2
from psycopg2.extras import RealDictCursor

DSN = os.getenv("DATABASE_URL", "dbname=vet_clinic user=postgres password=postgres host=localhost port=5432")


def get_conn():
    return psycopg2.connect(DSN)


def query(sql, params=None, one=False):
    """Executa um comando em transação própria (commit/rollback automático).
    Retorna lista de dicts (ou um dict se one=True); None se não houver resultado."""
    conn = get_conn()
    try:
        with conn, conn.cursor(cursor_factory=RealDictCursor) as cur:
            cur.execute(sql, params)
            if cur.description is None:
                return None
            rows = cur.fetchall()
            if one:
                return rows[0] if rows else None
            return rows
    finally:
        conn.close()
