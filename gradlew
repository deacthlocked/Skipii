#!/bin/sh
APP_HOME=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
import math


def chi2_bounds_95(dof: int) -> tuple[float, float]:
    """Intervalo de confianza ~95% para chi-cuadrado (usa scipy si existe, si no Wilson-Hilferty)."""
    try:
        from scipy.stats import chi2  # type: ignore
        return float(chi2.ppf(0.025, dof)), float(chi2.ppf(0.975, dof))
    except ImportError:
        # Aproximación normal de Wilson-Hilferty para z = +-1.96
        for z_low, z_high in ((-1.96, 1.96),):
            term_l = max(0.0, 1.0 - 2.0 / (9.0 * dof) + z_low * math.sqrt(2.0 / (9.0 * dof)))
            term_h = max(0.0, 1.0 - 2.0 / (9.0 * dof) + z_high * math.sqrt(2.0 / (9.0 * dof)))
            return dof * (term_l ** 3), dof * (term_h ** 3)
if [ -n "$JAVA_HOME" ]; then
  JAVA_CMD="$JAVA_HOME/bin/java"
else
  JAVA_CMD=java
fi
exec "$JAVA_CMD" -classpath "$APP_HOME/gradle/wrapper/gradle-wrapper.jar" org.gradle.wrapper.GradleWrapperMain "$@"
gcc -std=c11 -Wall -Wextra -O2 -pthread sam_stream.c -o sam_stream
