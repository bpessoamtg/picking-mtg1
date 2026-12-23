"""Chave das rotinas (2026-12-23): os dados só abrem a quem entrou na app com o
PIN ou a uma rotina com chave. A chave está só no PC, fora do repositório."""
import os


def cabecalho():
    p = os.path.join(os.path.expanduser('~'), 'Documents', 'picking-chaves', 'rotinas.txt')
    try:
        with open(p, encoding='utf-8') as f:
            return {'x-chave': f.read().strip()}
    except OSError:
        return {}
