"""Synthetic smart-meter data for the AMA-17 demo (T-13, spec 6.1-6.6, FR-01).

Synthetic data only. Values are assumptions chosen so that the demo can measure the effects named in the theme
(loss rate above 20 %, collection efficiency); they are not customer figures.
"""

from . import contract
from .config import GeneratorConfig
from .generator import Dataset, generate
from .topology import Customer, Meter, Topology, build_topology

# The only place the version is defined: pyproject.toml reads it for the wheel and the manifest records it.
# Bump whenever the generated values change; nb_backfill and the mock side must use the same version (04 D-66).
# tests/unit/data/test_version_pin.py pins the output of each version and fails if values change without a bump.
__version__ = "0.2.0"

__all__ = ["Customer", "Dataset", "GeneratorConfig", "Meter", "Topology", "__version__", "build_topology", "contract",
           "generate"]
