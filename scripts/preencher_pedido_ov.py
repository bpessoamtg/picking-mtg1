"""Quantidade pedida por OV e modelo, para a app comparar com o já entregue à pintura.

A mesma peça aparece às vezes em dois planos de pintura, e as entregas podem
ser em partes (100 + 100 de uma OV de 200). A app só sabe se uma linha aberta
ainda faz falta comparando o que a OV pede no SAP com tudo o que já saiu dela.

  1) python preencher_pedido_ov.py --listar-ovs
     lista JSON das OVs com linhas de pintura por acabar
  2) correr a consulta guardada linhas_ov_mt01 com essa lista (exportar json)
  3) python preencher_pedido_ov.py <export.json> [--aplicar]

Só escreve na tabela pintura_pedido_ov (sql/pintura_ov_e_login.sql).
"""
import argparse
import datetime
import json
import re
import sys
import urllib.error

from preencher_ref_pintura import NAO_PECA, pedido


def norm(s):
    return re.sub(r'\s+', '', str(s or '')).upper()


def linhas_abertas(dias):
    desde = (datetime.date.today() - datetime.timedelta(days=dias)).isoformat()
    planos = pedido('GET', '/plans?tipo=eq.pintura&data=gte.' + desde +
                    '&select=nome,plan_items(ov,ref,model,qty_pedida,qty_entregue)')
    out = {}
    for p in planos:
        for i in p['plan_items']:
            ov = (i.get('ov') or '').strip()
            if (i['qty_entregue'] or 0) >= (i['qty_pedida'] or 0) or not ov.isdigit() or not norm(i['model']):
                continue
            chave = (ov.lstrip('0'), norm(i['model']))
            out[chave] = out.get(chave) or norm(i.get('ref'))
    return out


def pedido_da_ov(modelo, ref, linhas_ov):
    def igual(mat, texto):
        ultima = texto.split()[-1] if texto.split() else ''
        return mat == modelo or norm(ultima) == modelo or norm(texto) == modelo
    pecas = [l for l in linhas_ov if not NAO_PECA.match(l[0])]
    hit = [l for l in pecas if igual(l[0], l[1])] or [l for l in pecas if ref and l[0] == ref]
    return sum(float(l[2] or 0) for l in hit) if hit else None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('export', nargs='?')
    ap.add_argument('--listar-ovs', action='store_true')
    ap.add_argument('--aplicar', action='store_true')
    ap.add_argument('--dias', type=int, default=62)
    a = ap.parse_args()

    abertas = linhas_abertas(a.dias)
    if a.listar_ovs:
        print(json.dumps(sorted({ov.zfill(10) for ov, _ in abertas})))
        return
    if not a.export:
        sys.exit('Falta o ficheiro exportado da consulta linhas_ov_mt01 (ou --listar-ovs).')

    d = json.load(open(a.export, encoding='utf-8'))
    cols = [c['nome'] for c in d['colunas']]
    iov, imat, itxt = cols.index('OV'), cols.index('MATERIAL'), cols.index('TEXTO')
    iq = next(cols.index(c) for c in ('QUANTIDADE', 'QTD', 'QTD_OV', 'KWMENG') if c in cols)
    por_ov = {}
    for r in d['linhas']:
        por_ov.setdefault(str(r[iov]).lstrip('0'), []).append((str(r[imat]).strip().upper(), str(r[itxt] or '').strip(), r[iq]))

    out, sem = [], 0
    for (ov, modelo), ref in abertas.items():
        q = pedido_da_ov(modelo, ref, por_ov.get(ov, []))
        if q:
            out.append({'ov': ov, 'modelo': modelo, 'pedido': q})
        else:
            sem += 1
    acao = 'gravados' if a.aplicar else 'a gravar (ensaio, usar --aplicar)'
    if a.aplicar and out:
        try:
            pedido('POST', '/rpc/importar_pedidos_ov', {'p_linhas': out})
        except urllib.error.HTTPError as e:
            if e.code == 404:
                sys.exit('Pedido das OV de pintura NÃO gravado: falta correr o sql/pintura_ov_e_login.sql no Supabase')
            raise
    print(f'Pedido das OV de pintura: {len(out)} modelos {acao}, {sem} sem OV ou modelo no SAP')


if __name__ == '__main__':
    main()
