/*
  63 - Cliente enviado à FIKON: o TELEFONE fixo deixa de ser enviado  -  11/12/2026
  Base: PRODUÇÃO (SQLPROD), banco dbgemco. Depende dos scripts 60 e 61 (já em produção).

  Decisão de 11/12/2026: o campo telefone (FONE) dos clientes foi limpo na FIKON (ACAL), porque o telefone fixo do
  Gemco tem muitos erros. Para ele não voltar a cada inclusão/atualização do cliente, as procedures passam a mandar
  Fone vazio. O CELULAR continua sendo enviado (com o filtro de telefone falso do script 61).

  O que faz: em SP_FIKON_INSERT_CLIENTE e SP_FIKON_INSERT_CLIENTE_CARGA, troca a expressão inteira do Fone
  (do comentário 'script 61: sem telefone falso' até '... else '''' end) as Fone') por:
      '' as Fone /* script 63: telefone fixo nao vai para a FIKON */
  Guarda as cópias <nome>_BKP63 antes. Só altera se achar o início e o fim da expressão do Fone uma única vez;
  se já tiver 'script 63', pula.
  Como rodar: no SSMS, conectado na PRODUÇÃO, banco dbgemco, executar o script INTEIRO (F5).
  Para voltar atrás: abrir a cópia _BKP63, trocar o nome pelo original e executar como ALTER.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

DECLARE @inicioFone nvarchar(max) =
    N'/* script 61: sem telefone falso */ dbo.FN_FIKON_TELEFONE_VALIDO(/* script 60: so com numero (minimo 7); telefone 1, senao telefone 2 */ case';
DECLARE @fimFone nvarchar(max) = N'else '''' end) as Fone';
DECLARE @novoFone nvarchar(max) = N''''' as Fone /* script 63: telefone fixo nao vai para a FIKON */';

DECLARE @procs TABLE (nome sysname PRIMARY KEY, def nvarchar(max));
INSERT INTO @procs (nome, def)
SELECT o.name, m.definition
FROM sys.objects o
JOIN sys.sql_modules m ON m.object_id = o.object_id
WHERE o.type = 'P'
  AND o.name IN ('SP_FIKON_INSERT_CLIENTE', 'SP_FIKON_INSERT_CLIENTE_CARGA');

DECLARE @nome sysname, @def nvarchar(max), @sql nvarchar(max), @bkp sysname;
DECLARE @posInicio int, @posFim int, @qtdInicio int, @qtdFim int;
DECLARE cr CURSOR LOCAL FAST_FORWARD FOR SELECT nome, def FROM @procs;
OPEN cr;
FETCH NEXT FROM cr INTO @nome, @def;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @qtdInicio = (LEN(@def) - LEN(REPLACE(@def, @inicioFone, N''))) / LEN(@inicioFone);
    SET @qtdFim = (LEN(@def) - LEN(REPLACE(@def, @fimFone, N''))) / LEN(@fimFone);
    SET @posInicio = CHARINDEX(@inicioFone, @def);
    SET @posFim = CHARINDEX(@fimFone, @def, @posInicio);

    IF CHARINDEX(N'script 63', @def) > 0
        PRINT @nome + ': ja esta na versao do script 63.';
    ELSE IF @qtdInicio <> 1 OR @qtdFim <> 1 OR @posInicio = 0 OR @posFim = 0
        PRINT @nome + ': expressao do Fone (scripts 60/61) nao confere. NADA alterado nesta procedure.';
    ELSE
    BEGIN
        SET @bkp = @nome + N'_BKP63';
        IF OBJECT_ID(N'dbo.' + @bkp) IS NULL
        BEGIN
            SET @sql = REPLACE(@def, N'[dbo].[' + @nome + N']', N'[dbo].[' + @bkp + N']');
            IF @sql = @def
                SET @sql = REPLACE(@def, N'PROC ' + @nome, N'PROC ' + @bkp);
            EXEC sys.sp_executesql @sql;
        END

        IF OBJECT_ID(N'dbo.' + @bkp) IS NULL
            PRINT @nome + ': nao foi possivel criar a copia ' + @bkp + '. NADA alterado nesta procedure.';
        ELSE
        BEGIN
            SET @sql = STUFF(@def, @posInicio, (@posFim + LEN(@fimFone)) - @posInicio, @novoFone);
            SET @sql = STUFF(@sql, PATINDEX(N'%CREATE%PROC%', @sql), LEN(N'CREATE'), N'ALTER');
            EXEC sys.sp_executesql @sql;
            PRINT @nome + ': alterada (script 63). Copia: ' + @bkp + '.';
        END
    END
    FETCH NEXT FROM cr INTO @nome, @def;
END
CLOSE cr;
DEALLOCATE cr;
GO

/* Conferência: versão e o trecho do Fone/Celular como ficou. */
SELECT o.name AS PROCEDURE_,
       CASE WHEN CHARINDEX(N'script 63', m.definition) > 0 THEN 'OK - script 63' ELSE 'SEM script 63' END AS VERSAO,
       SUBSTRING(m.definition, CHARINDEX(N'as Fone', m.definition) - 5, 160) AS TRECHO
FROM sys.objects o
JOIN sys.sql_modules m ON m.object_id = o.object_id
WHERE o.type = 'P' AND o.name IN ('SP_FIKON_INSERT_CLIENTE', 'SP_FIKON_INSERT_CLIENTE_CARGA');
