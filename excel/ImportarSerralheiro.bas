Attribute VB_Name = "ImportarSerralheiro"
Option Explicit

' =====================================================================
' Importar serralheiro (2026-12-21)
' Copia para a Tabela10 (folha "Reg Serralheiro") os trabalhos terminados
' na app da serralharia (app de picking) que ainda não passaram para o Excel.
' Uma linha por trabalho, no formato de sempre (colunas A a P). O Tempo (M)
' é o tempo real medido na app, sem as pausas. Depois de copiar, marca-os
' na app para não voltarem a vir. Não grava o ficheiro: grave como sempre.
' =====================================================================

Private Const SB_RPC As String = "https://cpoghfbbawubcmdtmpfj.supabase.co/rest/v1/rpc/"
Private Const SB_KEY As String = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImNwb2doZmJiYXd1YmNtZHRtcGZqIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODA0MDUzMDYsImV4cCI6MjA5NTk4MTMwNn0.fdInpb2SViVNmSg7VR0cYDK6qkGROfFm5OWGTBi8ORA"
' Chave do Excel: a verdadeira so existe na copia local (o repositorio e publico)
Private Const SB_CHAVE As String = "PREENCHER"

Public Sub ImportarSerralheiro()
    Dim lo As ListObject, txt As String, linhas() As String, c() As String
    Dim lr As ListRow, ids As String, i As Long, n As Long, passo As String

    On Error GoTo Falhou
    passo = "abrir a Tabela10"
    Set lo = ThisWorkbook.Worksheets("Reg Serralheiro").ListObjects("Tabela10")
    If UCase$(Trim$(lo.HeaderRowRange.Cells(1, 1).Value)) <> "OPERADOR" Or lo.ListColumns.Count < 16 Then
        MsgBox "A Tabela10 não tem o formato esperado (OPERADOR na coluna A e 16 colunas). Nada foi copiado.", vbExclamation, "Importar serralheiro"
        Exit Sub
    End If

    passo = "ler os trabalhos da app"
    txt = Replace(PedidoApp("serr_para_excel", "{}"), vbCr, "")
    If Len(Trim$(txt)) = 0 Then
        MsgBox "Não há trabalhos novos da serralharia para copiar.", vbInformation, "Importar serralheiro"
        Exit Sub
    End If

    passo = "escrever na Tabela10"
    Application.ScreenUpdating = False
    If Not lo.AutoFilter Is Nothing Then
        If lo.AutoFilter.FilterMode Then lo.AutoFilter.ShowAllData
    End If
    linhas = Split(txt, vbLf)
    For i = 0 To UBound(linhas)
        If Len(linhas(i)) > 0 Then
            c = Split(linhas(i), vbTab)
            If UBound(c) >= 13 Then
                Set lr = lo.ListRows.Add(AlwaysInsert:=True)
                With lr.Range
                    .Cells(1, 1).Value = c(1)                    ' A OPERADOR
                    .Cells(1, 2).Value = Val(c(2))               ' B QUANTIDADE
                    .Cells(1, 3).Value = Numero(c(3))            ' C OV
                    .Cells(1, 4).Value = Numero(c(4))            ' D OF
                    .Cells(1, 5).Value = Texto(c(5))             ' E MODELO
                    .Cells(1, 6).Value = Texto(c(6))             ' F TRABALHO
                    .Cells(1, 7).Value = Texto(c(7))             ' G ORIGEM
                    .Cells(1, 8).Value = Texto(c(8))             ' H ZONA DE AMASSADELA
                    .Cells(1, 9).Value = Texto(c(9))             ' I MOMENTO DA AMASSADELA
                    .Cells(1, 10).Value = Texto(c(10))           ' J OBSERVAÇÕES
                    .Cells(1, 11).Value = Data(c(11))            ' K DATA DE ENTREGA
                    .Cells(1, 12).Value = Data(c(12))            ' L DATA DE CONCLUSÃO
                    .Cells(1, 13).Value = Val(c(13)) / 86400#    ' M Tempo (real)
                    .Cells(1, 13).NumberFormat = "[h]:mm"
                    ' N, O e P: as fórmulas de sempre, se a tabela não as puser sozinha
                    If Not .Cells(1, 14).HasFormula Then .Cells(1, 14).Formula = "=IF(" & .Cells(1, 12).Address(False, False) & "="""",""Por concluir"",WEEKNUM(" & .Cells(1, 12).Address(False, False) & ",21))"
                    If Not .Cells(1, 15).HasFormula Then .Cells(1, 15).Formula = "=MONTH(" & .Cells(1, 11).Address(False, False) & ")"
                    If Not .Cells(1, 16).HasFormula Then .Cells(1, 16).Formula = "=YEAR(" & .Cells(1, 12).Address(False, False) & ")"
                End With
                ids = ids & IIf(Len(ids) > 0, ",", "") & c(0)
                n = n + 1
            End If
        End If
    Next i
    Application.ScreenUpdating = True
    If n = 0 Then
        MsgBox "A app respondeu num formato inesperado. Nada foi copiado.", vbExclamation, "Importar serralheiro"
        Exit Sub
    End If

    passo = "marcar na app as linhas copiadas"
    PedidoApp "serr_marcar_excel", "{""p_ids"":[" & ids & "]}"
    lo.ListRows(lo.ListRows.Count).Range.Cells(1, 1).Select
    MsgBox n & " trabalho(s) da serralharia copiado(s) para a Tabela10." & vbCrLf & "Grave o ficheiro.", vbInformation, "Importar serralheiro"
    Exit Sub

Falhou:
    Application.ScreenUpdating = True
    If passo = "marcar na app as linhas copiadas" Then
        MsgBox "As " & n & " linhas foram copiadas, mas não consegui marcá-las na app (" & Err.Description & ")." & vbCrLf & _
               "Se voltar a importar, elas vêm outra vez: apague as repetidas no fim da Tabela10.", vbExclamation, "Importar serralheiro"
    Else
        MsgBox "Não consegui " & passo & ": " & Err.Description & IIf(n > 0, vbCrLf & n & " linha(s) já tinham sido copiadas e não ficaram marcadas na app.", ""), vbExclamation, "Importar serralheiro"
    End If
End Sub

' Chama uma função da app; devolve o texto da resposta (UTF-8)
Private Function PedidoApp(funcao As String, corpo As String) As String
    Dim h As Object, s As Object, r As String
    Set h = CreateObject("MSXML2.XMLHTTP.6.0")
    h.Open "POST", SB_RPC & funcao, False
    h.setRequestHeader "apikey", SB_KEY
    h.setRequestHeader "Authorization", "Bearer " & SB_KEY
    h.setRequestHeader "x-chave", SB_CHAVE
    h.setRequestHeader "Content-Type", "application/json"
    h.setRequestHeader "Accept", "application/json"
    h.send corpo
    If h.Status < 200 Or h.Status >= 300 Then Err.Raise vbObjectError + 1, , "a app respondeu " & h.Status & " " & Left$(h.responseText, 200)
    Set s = CreateObject("ADODB.Stream")
    s.Type = 1: s.Open: s.Write h.responseBody: s.Position = 0
    s.Type = 2: s.Charset = "utf-8"
    r = s.ReadText
    s.Close
    PedidoApp = TextoJson(r)
End Function

' A resposta é um texto JSON ("..."): tira as aspas e as sequências \t \n \" \\ \uXXXX
Private Function TextoJson(ByVal j As String) As String
    Dim i As Long, ch As String, out As String
    j = Trim$(j)
    If j = "null" Or j = "" Then Exit Function
    If Left$(j, 1) <> """" Then TextoJson = j: Exit Function
    j = Mid$(j, 2, Len(j) - 2)
    i = 1
    Do While i <= Len(j)
        ch = Mid$(j, i, 1)
        If ch = "\" And i < Len(j) Then
            i = i + 1
            Select Case Mid$(j, i, 1)
                Case "t": out = out & vbTab
                Case "n": out = out & vbLf
                Case "r": out = out & vbCr
                Case "b", "f":
                Case "u": out = out & ChrW(CLng("&H" & Mid$(j, i + 1, 4))): i = i + 4
                Case Else: out = out & Mid$(j, i, 1)
            End Select
        Else
            out = out & ch
        End If
        i = i + 1
    Loop
    TextoJson = out
End Function

Private Function Numero(s As String) As Variant
    s = Trim$(s)
    If Len(s) > 0 And Not s Like "*[!0-9]*" Then Numero = CDbl(s) Else Numero = Texto(s)
End Function

' Texto livre: nunca vira fórmula; vazio fica célula vazia
Private Function Texto(s As String) As Variant
    s = Trim$(s)
    If Len(s) = 0 Then
        Texto = Empty
    ElseIf InStr("=+-@", Left$(s, 1)) > 0 Then
        Texto = "'" & s
    Else
        Texto = s
    End If
End Function

Private Function Data(s As String) As Variant
    If Len(s) >= 10 Then Data = DateSerial(CInt(Left$(s, 4)), CInt(Mid$(s, 6, 2)), CInt(Mid$(s, 9, 2))) Else Data = Empty
End Function
