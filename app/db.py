import os
from contextlib import contextmanager
from pathlib import Path

from psycopg.conninfo import make_conninfo
from psycopg.rows import dict_row
from psycopg_pool import ConnectionPool

_env_file = Path(__file__).resolve().parent.parent / ".env"
if _env_file.exists():
    for line in _env_file.read_text(encoding="utf-8").splitlines():
        key, sep, value = line.partition("=")
        if sep:
            os.environ.setdefault(key.strip(), value.strip())

ROLES = {"admin": "clinic_admin", "doctor": "clinic_doctor", "secretary": "clinic_secretary"}

pool = ConnectionPool(
    make_conninfo(
        host=os.environ.get("DB_HOST", "127.0.0.1"),
        port=os.environ.get("DB_PORT", "5433"),
        dbname="clinic",
        user="clinic_app",
        password=os.environ["APP_DB_PASSWORD"],
    ),
    min_size=1,
    max_size=10,
    open=False,
    kwargs={"row_factory": dict_row},
)


class LoginRequired(Exception):
    pass


def authenticate(username, password):
    with pool.connection() as conn:
        return conn.execute("SELECT * FROM authenticate(%s, %s)", (username, password)).fetchone()


@contextmanager
def connect(user):
    """One transaction running with the privileges of the logged-in user."""
    with pool.connection() as conn:
        if not conn.execute("SELECT is_user_active(%s) AS ok", (user["user_id"],)).fetchone()["ok"]:
            raise LoginRequired
        conn.execute(f"SET LOCAL ROLE {ROLES[user['role']]}")
        conn.execute("SELECT set_config('clinic.user_id', %s, true)", (str(user["user_id"]),))
        yield conn
