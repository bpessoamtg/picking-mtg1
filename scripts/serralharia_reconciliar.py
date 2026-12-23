"""Fecho inicial (uma vez): dá por resolvidas as rejeições da linha que os
serralheiros já fizeram e que estão na Tabela10 ("Reg Serralheiro") do
Expedição_Colunas_2026.xlsm, lançadas a partir das folhas em papel.

  python serralharia_reconciliar.py <pendentes.json> [--aplicar]

Junta uma rejeição a linhas da Tabela10 com a mesma OF e o mesmo trabalho,
concluídas no próprio dia da rejeição ou depois, gastando as quantidades pela
ordem das datas. Só fecha o que encontra; o resto continua pendente na app,
onde o admin o pode dar por resolvido.
"""
import argparse
import datetime
import json
import os
import re
import shutil
import tempfile
import unicodedata
import urllib.error
import urllib.request

import openpyxl

from chave import cabecalho  # noqa: E402

SUPABASE_URL = 'https://cpoghfbbawubcmdtmpfj.supabase.co'
ANON_KEY = ('eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImNwb2do'
            'ZmJiYXd1YmNtZHRtcGZqIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODA0MDUzMDYsImV4cCI6MjA5'
            'NTk4MTMwNn0.fdInpb2SViVNmSg7VR0cYDK6qkGROfFm5OWGTBi8ORA')
EXCEL = os.path.join(os.path.expanduser('~'), 'OneDrive - METALOGALVA - IRMÃOS SILVAS, S.A',
                     'Ficheiros de David Ribeiro - DL', 'Expedição', 'Colunas', 'Expedição_Colunas_2026.xlsm')


def norm(t):
    t = unicodedata.normalize('NFKD', str(t or '')).encode('ascii', 'ignore').decode().lower().strip()
    return re.sub(r'\s+', ' ', t)


def digitos(v):
    return re.sub(r'\D', '', str(v or '')).lstrip('0')


def data(v):
    if isinstance(v, datetime.datetime):
        return v.date()
    if isinstance(v, datetime.date):
        return v
    if isinstance(v, (int, float)) and v > 40000:
        return datetime.date(1899, 12, 30) + datetime.timedelta(days=int(v))
    return None


def tabela10():
    tmp = os.path.join(tempfile.mkdtemp(), 'copia.xlsm')
    shutil.copy2(EXCEL, tmp)
    wb = openpyxl.load_workbook(tmp, data_only=True, read_only=True)
    ws = wb['Reg Serralheiro']
    linhas = []
    for i, r in enumerate(ws.iter_rows(min_row=2, max_col=12, values_only=True), start=2):
        concl = data(r[11])
        if not concl or concl < datetime.date(2026, 11, 1):
            continue
        try:
            qtd = float(r[1] or 0)
        except (TypeError, ValueError):
            continue
        linhas.append({'linha': i, 'qtd': qtd, 'resto': qtd, 'of': digitos(r[3]), 'trabalho': norm(r[5]),
                       'concl': concl, 'operador': r[0]})
    return linhas


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('pendentes')
    ap.add_argument('--aplicar', action='store_true')
    a = ap.parse_args()

    d = json.load(open(a.pendentes, encoding='utf-8'))
    cols = [c['nome'] for c in d['colunas']]
    rej = sorted((dict(zip(cols, l)) for l in d['linhas']), key=lambda x: x['datins'])
    t10 = sorted(tabela10(), key=lambda x: (x['concl'], x['linha']))

    fechar, parcial, nada = [], [], []
    for r in rej:
        precisa = float(r['qtd_pendente'] if r['qtd_pendente'] is not None else r['qtd_rej'])
        dia = datetime.date.fromisoformat(r['datins'][:10])
        of, trab = digitos(r['of']), norm(r['motivo'])
        if trab == 'portinhola ao contrario':
            trab = 'portinhola ao contrario'
        usado = 0.0
        for t in t10:
            if usado >= precisa:
                break
            if t['resto'] <= 0 or not of or t['of'] != of or t['trabalho'] != trab or t['concl'] < dia:
                continue
            tira = min(t['resto'], precisa - usado)
            t['resto'] -= tira
            usado += tira
        if usado >= precisa:
            fechar.append((r, precisa))
        elif usado > 0:
            parcial.append((r, usado))
        else:
            nada.append(r)

    print(f'{len(rej)} rejeições: {len(fechar)} já feitas na Tabela10, {len(parcial)} feitas em parte, '
          f'{len(nada)} sem registo (continuam pendentes)')
    if not a.aplicar:
        return
    corpo = [{'idrejeicao': str(r['idrejeicao']), 'quantidade': q,
              'motivo': 'Já registado na Tabela10 (folhas em papel)', 'por': 'fecho inicial'}
             for r, q in fechar + parcial]
    h = {'apikey': ANON_KEY, 'Authorization': 'Bearer ' + ANON_KEY, **cabecalho(), 'Content-Type': 'application/json',
         'Prefer': 'resolution=ignore-duplicates,return=minimal'}
    req = urllib.request.Request(SUPABASE_URL + '/rest/v1/serr_resolvidos', data=json.dumps(corpo).encode(),
                                 headers=h, method='POST')
    try:
        urllib.request.urlopen(req, timeout=60).read()
    except urllib.error.HTTPError as e:
        raise SystemExit(f'HTTP {e.code}: {e.read().decode("utf-8", "replace")[:300]}')
    print(f'Gravadas {len(corpo)} rejeições como resolvidas.')


if __name__ == '__main__':
    main()
