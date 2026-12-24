import pathlib
import sys
import unittest

import yaml
from jinja2 import Environment, StrictUndefined


ANSIBLE = pathlib.Path(__file__).resolve().parents[1]
SERVERS = pathlib.Path(sys.argv.pop(1)) if len(sys.argv) > 1 else ANSIBLE.parent / "servers.yml"
HOST = "dev-fsn1-3"
TAIL_IP = "100.127.21.49"
HOST_KEY = "SHA256:fixture-only"
# Выключатель в dev_migrated_services → роль, которую он возвращает выкатке.
SWITCHES = {
    "heartbeat": "heartbeat",
    "ports": "ports",
    "dockergc": "dockergc",
    "diskguard": "dockergc",
    "browser_tabs_sweep": "browser",
    "updates": "updates",
    "agents": "agents",
    "paseo": "paseo",
}

environment = Environment(undefined=StrictUndefined)
environment.filters["bool"] = lambda value: str(value).lower() in {"1", "on", "true", "yes"}


def load(path):
    with path.open(encoding="utf-8") as file:
        return yaml.safe_load(file)


def evaluate(expressions, **values):
    if isinstance(expressions, str):
        expressions = [expressions]
    return all(environment.compile_expression(expression, undefined_to_none=False)(**values)
               for expression in expressions)


class MigratedRuntimeTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.play = load(ANSIBLE / "site.yml")[0]
        cls.roles = {role["role"]: role for role in cls.play["roles"]}
        cls.tasks = load(ANSIBLE / "preflight-migrated-runtime.yml")
        cls.assertions = {
            task["name"]: task["ansible.builtin.assert"]["that"]
            for task in cls.tasks if "ansible.builtin.assert" in task
        }

    def test_inventory_opts_in_only_migrated_host(self):
        group = load(SERVERS)["all"]["children"]["dev"]
        self.assertNotIn("dev_preserve_migrated_runtime", group["vars"])
        self.assertEqual(
            [name for name, host in group["hosts"].items() if host.get("dev_preserve_migrated_runtime")],
            [HOST],
        )
        host = group["hosts"][HOST]
        self.assertEqual(host["dev_migrated_services"].keys(), SWITCHES.keys())
        volume = host["dev_migrated_volume"]
        self.assertEqual(volume["device"], "/dev/disk/by-id/scsi-0HC_Volume_107965345")
        self.assertEqual(host["bookmarks_state_dir"], "/var/lib/vps-dev/bookmarks-dev-fsn1-3")
        self.assertLessEqual(
            {"/home/dev/.paseo", "/home/dev/.claude", "/home/dev/.codex"},
            volume["binds"].keys(),
        )
        self.assertTrue(volume["paths"])

    def test_preflight_is_first_and_reads_only_metadata(self):
        first = self.play["pre_tasks"][0]
        self.assertEqual(first["ansible.builtin.import_tasks"], "preflight-migrated-runtime.yml")
        self.assertEqual(first["tags"], "always")
        self.assertTrue(evaluate(first["when"], dev_preserve_migrated_runtime=True))
        self.assertFalse(evaluate(first["when"]))

        readonly = {
            "/usr/bin/tailscale": "ip",
            "/usr/bin/ssh-keygen": "-lf",
            "/usr/bin/passwd": "-S",
            "/usr/bin/systemctl": "is-active",
            "/usr/bin/stat": "-L",
            "/usr/bin/findmnt": None,
        }
        for task in self.tasks:
            with self.subTest(task=task["name"]):
                modules = {key for key in task if key.startswith("ansible.builtin.")}
                self.assertEqual(len(modules), 1)
                self.assertLessEqual(modules, {"ansible.builtin.assert", "ansible.builtin.command", "ansible.builtin.debug"})
                if "ansible.builtin.command" in modules:
                    argv = task["ansible.builtin.command"]["argv"]
                    self.assertIn(argv[0], readonly)
                    if readonly[argv[0]]:
                        self.assertEqual(argv[1], readonly[argv[0]])
                    self.assertIs(task["changed_when"], False)
                    self.assertIs(task["check_mode"], False)

        volume_probe = next(
            task["ansible.builtin.command"]["argv"] for task in self.tasks
            if task["name"] == "Получить номер устройства смонтированной ext4"
        )
        self.assertEqual(volume_probe[volume_probe.index("--types") + 1], "ext4")
        self.assertEqual(volume_probe[volume_probe.index("--options") + 1], "rw")
        self.assertEqual(volume_probe[volume_probe.index("--mountpoint") + 1], "{{ dev_migrated_volume.mountpoint }}")

    def test_rejects_wrong_connection_and_mount(self):
        access = self.assertions["Проверить параметры входа и тома перенесённой машины"]
        values = dict(dev_in_tailnet=True, ansible_user="dev", dev_host_fingerprint=HOST_KEY,
                      dev_migrated_volume={"binds": {"a": "b"}, "paths": ["c"]})
        self.assertTrue(evaluate(access, **values))
        self.assertFalse(evaluate(access, **dict(values, dev_in_tailnet=False)))
        self.assertFalse(evaluate(access, **dict(values, ansible_user="root")))

        pinned = self.assertions["Сверить адрес подключения и отпечаток из реестра"]
        values = dict(ansible_host=TAIL_IP, dev_host_fingerprint=HOST_KEY,
                      migrated_tailnet_addresses={"stdout_lines": [TAIL_IP]},
                      migrated_ssh_host_key={"stdout": f"256 {HOST_KEY} (ED25519)"})
        self.assertTrue(evaluate(pinned, **values))
        self.assertFalse(evaluate(pinned, **dict(values, ansible_host="203.0.113.1")))
        self.assertFalse(evaluate(pinned, **dict(values, dev_host_fingerprint="SHA256:wrong-fixture")))

        locked = self.assertions["Убедиться, что пароль root заблокирован"]
        self.assertTrue(evaluate(locked, migrated_root_password={"stdout": "root L"}))
        self.assertFalse(evaluate(locked, migrated_root_password={"stdout": "root P"}))

        mounted = self.assertions["Сверить mountpoint с устройством из servers.yml"]
        self.assertTrue(evaluate(mounted, migrated_volume_device={"stdout": "8:16"},
                                 migrated_volume_mount={"stdout": "8:16"}))
        self.assertFalse(evaluate(mounted, migrated_volume_device={"stdout": "8:16"},
                                  migrated_volume_mount={"stdout": "8:1"}))
        bind = self.assertions["Сверить источники рабочих bind mounts"]
        self.assertTrue(evaluate(bind, item={"stdout_lines": ["2064:99", "2064:99"]}))
        self.assertFalse(evaluate(bind, item={"stdout_lines": ["2064:99", "2064:100"]}))

    def runs(self, name, **values):
        role = self.roles[name]
        values = dict(values, ansible_check_mode=False)
        for key, template in role.get("vars", {}).items():
            if key.endswith("_enabled"):
                values[key] = environment.from_string(template).render(**values)
        return evaluate(role["when"], **values)

    def test_each_service_has_its_own_switch(self):
        for name in dict.fromkeys(SWITCHES.values()):
            with self.subTest(role=name):
                self.assertTrue(self.runs(name))
                self.assertFalse(self.runs(name, dev_preserve_migrated_runtime=True))
        for switch, own in SWITCHES.items():
            for name in dict.fromkeys(SWITCHES.values()):
                with self.subTest(switch=switch, role=name):
                    self.assertEqual(name == own, self.runs(
                        name, dev_preserve_migrated_runtime=True, dev_migrated_services={switch: True}))

        # Уборка Docker и сторож диска живут в одной роли, но включаются порознь.
        variables = self.roles["dockergc"]["vars"]
        for switch in ("dockergc", "diskguard"):
            for key in ("dockergc", "diskguard"):
                value = environment.from_string(variables[f"{key}_enabled"]).render(
                    dev_preserve_migrated_runtime=True, dev_migrated_services={switch: True})
                self.assertEqual(value.strip(), str(key == switch))

        # Второй браузер на перенесённой машине не поднимается: порт занят.
        sweep_only = self.roles["browser"]["vars"]["browser_sweep_only"]
        self.assertEqual(environment.from_string(sweep_only).render(dev_preserve_migrated_runtime=True), "True")
        self.assertEqual(environment.from_string(sweep_only).render(), "False")
        tasks = load(ANSIBLE / "roles/browser/tasks/main.yml")
        install = next(task for task in tasks if task.get("ansible.builtin.import_tasks") == "install.yml")
        self.assertFalse(evaluate(install["when"], browser_sweep_only=True))
        self.assertTrue(evaluate(install["when"], browser_sweep_only=False))

    def test_only_migrated_host_preserves_conflicting_roles_and_root_lock(self):
        everything = dict.fromkeys(SWITCHES, True)
        for name in ("dockerd", "dbclient", "monitor", "session"):
            with self.subTest(role=name):
                self.assertTrue(self.runs(name))
                self.assertFalse(self.runs(name, dev_preserve_migrated_runtime=True,
                                           dev_migrated_services=everything))
        for name in ("base", "firewall", "bookmarks", "logs", "mail", "style"):
            self.assertNotIn("dev_preserve_migrated_runtime", str(self.roles[name].get("when", "")))

        user = load(ANSIBLE / "roles/base/tasks/user.yml")
        password_task = next(task for task in user if task["name"] == "Пароль root для аварийной веб-консоли")
        self.assertTrue(evaluate(password_task["when"], base_root_password="fixture-only"))
        self.assertFalse(evaluate(password_task["when"], base_root_password="fixture-only",
                                  dev_preserve_migrated_runtime=True))


if __name__ == "__main__":
    unittest.main()
