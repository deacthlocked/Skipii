import numpy as np

# Estado inicial |00>
state = np.zeros(4, dtype=np.complex128)
state[0] = 1.0

H = (1.0 / np.sqrt(2)) * np.array([[1, 1], [1, -1]], dtype=np.complex128)
CNOT = np.array([
    [1, 0, 0, 0],
    [0, 1, 0, 0],
    [0, 0, 0, 1],
    [0, 0, 1, 0],
], dtype=np.complex128)

# Circuito de Bell: (H x I) seguido de CNOT
state = np.kron(H, np.eye(2, dtype=np.complex128)) @ state
state = CNOT @ state

probs = np.abs(state) ** 2
print("Probabilidades |00>, |01>, |10>, |11>:", np.round(probs, 4))
