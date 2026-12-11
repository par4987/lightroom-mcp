"""Drift guard for the merged SKILL.md contract.

A skill ships as instructions with no hook to intercept a tool call, so the
wording IS the enforcement: these tests fail when a future edit quietly turns a
gate back into a suggestion, drops a measurement script, or cites a reference
that does not exist.

Standard library only.
"""

import os
import re
import unittest

SKILL_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SKILL = os.path.join(SKILL_DIR, "SKILL.md")

# The mutating tools the propose gate has to name. Dropping one is the failure
# mode this test exists to catch.
MUTATING_TOOLS = (
    "set_develop_settings",
    "set_white_balance",
    "add_local_adjustment",
    "add_ai_mask",
    "ai_denoise",
    "apply_auto",
    "copy_develop_settings",
    "create_snapshot",
)

SCRIPTS = (
    "photo-metrics.py",
    "photo-metrics.ps1",
    "detect_dust.py",
    "correlate_dust.py",
    "estimate_noise.py",
    "run_evals.py",
)


class SkillContractTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        with open(SKILL, encoding="utf-8") as fh:
            cls.text = fh.read()

    def test_propose_is_the_documented_default(self):
        self.assertIn("Por defecto estás en **`propose`**", self.text)

    def test_mode_gate_is_stated_as_a_requirement(self):
        # The load-bearing wording. Softening it drops the only enforcement.
        self.assertIn("`mode` es una compuerta dura", self.text)
        self.assertIn("NO llames herramientas que escriben", self.text)

    def test_gate_names_the_mutating_tools(self):
        for tool in MUTATING_TOOLS:
            self.assertIn(tool, self.text, "gate lost the tool: " + tool)

    def test_gate_still_allows_reading_and_previewing(self):
        self.assertIn("Leer, previsualizar y proponer siempre está permitido", self.text)

    def test_an_explicit_yes_switches_modes(self):
        self.assertIn("después de una propuesta que ya hiciste y aprobó", self.text)

    def test_evidence_labels_survive(self):
        # An invented number is worse than none because it looks measured.
        for label in ("Medición", "Dato del archivo", "Dato del usuario", "Inspección visual", "Inferencia"):
            self.assertIn(label, self.text)

    def test_no_numbers_without_measurement(self):
        self.assertIn("Si no pudiste medir, dilo una vez al principio", self.text)

    def test_dust_needs_both_stages(self):
        self.assertIn("dos etapas, la segunda no es opcional", self.text)
        self.assertIn("dos **escenas distintas**", self.text)
        self.assertIn("`persistent` es la palabra honesta", self.text)

    def test_noise_budget_is_a_ceiling(self):
        self.assertIn("`headroom_stops`", self.text)
        self.assertIn("junto con", self.text)

    def test_honest_limits_are_stated(self):
        self.assertIn("necesitan un **export a resolución completa**", self.text)
        self.assertIn("Una sola foto nunca decide", self.text)
        self.assertIn("JPEG renderizado, no el sensor", self.text)

    def test_recoverable_vs_lost_is_explained(self):
        self.assertIn("no hay dato", self.text)
        self.assertIn("puede tener margen", self.text)

    def test_references_cited_in_the_table_exist_on_disk(self):
        # The table in "Diagnosticar" names files; a rename must not leave a
        # dangling pointer.
        cited = set(re.findall(r"references/([0-9A-Za-z._-]+\.md)", self.text))
        self.assertTrue(cited, "no reference is cited")
        for name in cited:
            path = os.path.join(SKILL_DIR, "references", name)
            self.assertTrue(os.path.exists(path), "cited reference missing: " + name)

    def test_measurement_scripts_exist_on_disk(self):
        for name in SCRIPTS:
            path = os.path.join(SKILL_DIR, "scripts", name)
            self.assertTrue(os.path.exists(path), "missing script: " + name)

    def test_eval_assets_exist_on_disk(self):
        for name in ("evals.json", "trigger-evals.json", "cases.json", "rubric.md"):
            path = os.path.join(SKILL_DIR, "evals", name)
            self.assertTrue(os.path.exists(path), "missing eval asset: " + name)


if __name__ == "__main__":
    unittest.main()
