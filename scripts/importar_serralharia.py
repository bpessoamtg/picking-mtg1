"""Copia para a app de picking os dados da serralharia.

Três ficheiros exportados pelas consultas guardadas (a tarefa das 8h30/16h corre-as):
  serr_pendentes_linha   (CPIS)     rejeições da linha de colunas ainda por fazer no inTouch
  serr_catalogo_colunas  (CPIS)     OV / OF / modelo da lista mestre das colunas (12 meses)
  serr_stock_modificado  (HANAPRD)  linhas de OV com utilização "Stock Modificado"

  python importar_serralharia.py <pendentes.json> <catalogo.json> <stock_modificado.json> [--aplicar]

Sem --aplicar só conta o que faria. O catálogo vai em lotes e só substitui o
anterior no fim (recusa leituras muito mais pequenas); os pendentes recusam
uma leitura vazia.
"""
import argparse
import datetime
import json
import sys
import urllib.error
import urllib.request

from chave import cabecalho  # noqa: E402

SUPABASE_URL = 'https://cpoghfbbawubcmdtmpfj.supabase.co'
ANON_KEY = ('eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImNwb2do'
            'ZmJiYXd1YmNtZHRtcGZqIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODA0MDUzMDYsImV4cCI6MjA5'
            'NTk4MTMwNn0.fdInpb2SViVNmSg7VR0cYDK6qkGROfFm5OWGTBi8ORA')

# Os motivos da linha com a grafia da lista de validação da Tabela10
TRABALHOS = {
    'portinhola ao contrario': 'Portinhola ao contrário',
    'falta furacão': 'Falta furação',
    'falta furacao': 'Falta furação',
}


def rpc(funcao, corpo):
    h = {'apikey': ANON_KEY, 'Authorization': 'Bearer ' + ANON_KEY, **cabecalho(), 'Content-Type': 'application/json'}
    req = urllib.request.Request(SUPABASE_URL + '/rest/v1/rpc/' + funcao,
                                 data=json.dumps(corpo).encode(), headers=h, method='POST')
    try:
        with urllib.request.urlopen(req, timeout=120) as r:
            return json.loads(r.read().decode('utf-8') or 'null')
    except urllib.error.HTTPError as e:
        raise RuntimeError(f'HTTP {e.code}: {e.read().decode("utf-8", "replace")[:300]}') from None


def ler(caminho):
    d = json.load(open(caminho, encoding='utf-8'))
    nomes = [c['nome'].lower() for c in d['colunas']]
    return [dict(zip(nomes, l)) for l in d['linhas']]


def hora_local(txt):
    """O inTouch grava a hora de Portugal sem fuso; o Supabase precisa do fuso."""
    if not txt:
        return None
    return datetime.datetime.fromisoformat(txt[:19]).astimezone().isoformat()


def so_data(txt):
    return txt[:10] if txt else None


def texto(v):
    v = (v if v is not None else '')
    return str(v).strip()


def trabalho(motivo):
    m = texto(motivo)
    return TRABALHOS.get(m.lower(), m)


def pendentes(linhas):
    out = []
    for l in linhas:
        out.append({
            'idrejeicao': str(l['idrejeicao']),
            'ov': texto(l['ov']),
            'posnr': texto(l['posnr']),
            'of': texto(l['of']).upper().replace('OF', '') or None,
            'material': texto(l['material']),
            'modelo': texto(l['modelo']) or texto(l['material']),
            'designacao': texto(l['designacao']),
            'qtd': l['qtd_pendente'] if l['qtd_pendente'] is not None else l['qtd_rej'],
            'origem': texto(l['origem']) or 'Linha',
            'motivo': trabalho(l['motivo']),
            'obs': texto(l['obs']),
            'zona_amassadela': texto(l['zona_amassadela']) or None,
            'momento_amassadela': texto(l['momento_amassadela']) or None,
            'rejeitado_em': hora_local(l['datins']),
            'data_ov': so_data(l['dataov']),
            'prioridade': l['codprio'],
            'extra': str(l['extra']) in ('1', 'True', 'true'),
            'acabamento': texto(l['acabamento']),
        })
    return out


def catalogo(linhas, stock_mod):
    mod = {(texto(s['ov']), texto(s['material']).upper()) for s in stock_mod}
    out, vistos = [], set()
    for l in linhas:
        ov, modelo = texto(l['ov']), texto(l['modelo'])
        chave = (ov, modelo.upper())
        vistos.add(chave)
        out.append({
            'ov': ov,
            'of': texto(l['of']) or None,
            'modelo': modelo,
            'designacao': texto(l['designacao']),
            'cliente': texto(l['cliente']),
            'quantidade': l['quantidade'],
            'utilizacao': 'Stock Modificado' if chave in mod else None,
            'data': so_data(l['data']),
        })
    # Alterações do parque que ainda não estão na lista mestre das colunas
    for s in stock_mod:
        chave = (texto(s['ov']), texto(s['material']).upper())
        if chave in vistos:
            continue
        vistos.add(chave)
        out.append({'ov': chave[0], 'of': None, 'modelo': texto(s['material']), 'designacao': '',
                    'cliente': '', 'quantidade': s['quantidade'], 'utilizacao': 'Stock Modificado',
                    'data': None})
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('pendentes')
    ap.add_argument('catalogo')
    ap.add_argument('stock_modificado')
    ap.add_argument('--aplicar', action='store_true')
    a = ap.parse_args()

    p = pendentes(ler(a.pendentes))
    c = catalogo(ler(a.catalogo), ler(a.stock_modificado))
    n_mod = sum(1 for x in c if x['utilizacao'])
    if not a.aplicar:
        print(f'Serralharia (simulação): {len(p)} rejeições da linha, {len(c)} colunas na pesquisa '
              f'({n_mod} de Stock Modificado)')
        return
    erros = []
    try:
        r = rpc('importar_serr_pendentes', {'p_linhas': p})
        txt_p = f"{r['agora']} rejeições da linha (antes {r['antes']})"
    except Exception as e:
        txt_p = 'rejeições NÃO importadas'
        erros.append(f'pendentes: {e}')
    # Catálogo em lotes com uma versão nova; só no fim substitui o anterior
    versao = datetime.datetime.now().strftime('%Y%m%d%H%M%S')
    try:
        for i in range(0, len(c), 2000):
            rpc('importar_serr_catalogo', {'p_versao': versao, 'p_linhas': c[i:i + 2000]})
        r = rpc('ativar_serr_catalogo', {'p_versao': versao})
        if r['ok']:
            txt_c = f"{r['agora']} colunas na pesquisa ({n_mod} de Stock Modificado)"
        else:
            txt_c = 'pesquisa NÃO atualizada'
            erros.append(f"catálogo: leitura com {r['lidas']} linhas, menos do que as {r['antes']} gravadas; ficou a anterior")
    except Exception as e:
        txt_c = 'pesquisa NÃO atualizada'
        erros.append(f'catálogo: {e}')
        try:
            rpc('ativar_serr_catalogo', {'p_versao': versao, 'p_descartar': True})
        except Exception:
            pass
    print(f'Serralharia: {txt_p}; {txt_c}')
    for e in erros:
        print('  ' + e)
    sys.exit(1 if erros else 0)


if __name__ == '__main__':
    main()
