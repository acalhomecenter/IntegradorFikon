/*
  60 - Cliente enviado à FIKON: telefone e celular só quando houver número  -  11/12/2026
  Base: PRODUÇÃO (SQLPROD), banco dbgemco.

  Problema: na ACAL (FIKON) 18.802 clientes ficaram com só o DDD no telefone ("85", "085") e 1.704 no celular.
  As procedures de cliente montavam:
      isnull(isnull(ecli.dddfone1,ecli.dddfone2),'')+isnull(isnull(ecli.fone1,ecli.fone2),'') as Fone
      isnull(ecli.dddcel,'')+isnull(ecli.FONECEL,'') as Celular
    - quando o Gemco tem o DDD e não tem o número, ia só o DDD;
    - quando o fone1 está gravado vazio ('', não NULL), o isnull não passava para o fone2 e o segundo telefone se
      perdia; e o DDD podia ser do telefone 1 com o número do telefone 2.

  O que muda (em toda procedure SP_FIKON_*CLIENTE* que tiver as duas expressões acima, ex.: SP_FIKON_INSERT_CLIENTE
  e SP_FIKON_INSERT_CLIENTE_CARGA):
    - Fone: telefone 1 (DDD 1 + número 1) se o número 1 tiver pelo menos 7 caracteres; senão telefone 2 (DDD 2, ou
      DDD 1 se o 2 estiver vazio, + número 2) se o número 2 tiver pelo menos 7; senão vazio.
    - Celular: DDD do celular + número, só se o número tiver pelo menos 7 caracteres; senão vazio.

  Segurança: só altera a procedure em que as DUAS expressões antigas forem achadas exatamente; guarda a cópia
  <nome>_BKP60 antes; se a procedure já tiver 'script 60', pula. Nada é alterado se as expressões não baterem.
  Como rodar: no SSMS, conectado na PRODUÇÃO, banco dbgemco, executar o script INTEIRO (F5).
  Para voltar atrás: abrir a cópia _BKP60, trocar o nome pelo original e executar como ALTER.
  OBS.: preparado com o SQL do Gemco fora do ar; rodar ANTES no DEV (DB-TREINO) e conferir o resultado do teste no fim.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

DECLARE @deFone nvarchar(max) =
    N'isnull(isnull(ecli.dddfone1,ecli.dddfone2),'''')+isnull(isnull(ecli.fone1,ecli.fone2),'''') as Fone';
DECLARE @paraFone nvarchar(max) =
    N'/* script 60: so com numero (minimo 7); telefone 1, senao telefone 2 */ ' +
    N'case when len(ltrim(rtrim(isnull(convert(varchar(30), ecli.fone1), '''')))) >= 7 ' +
    N'then ltrim(rtrim(isnull(convert(varchar(10), ecli.dddfone1), ''''))) + ltrim(rtrim(convert(varchar(30), ecli.fone1))) ' +
    N'when len(ltrim(rtrim(isnull(convert(varchar(30), ecli.fone2), '''')))) >= 7 ' +
    N'then ltrim(rtrim(isnull(nullif(ltrim(rtrim(convert(varchar(10), ecli.dddfone2))), ''''), isnull(convert(varchar(10), ecli.dddfone1), '''')))) + ltrim(rtrim(convert(varchar(30), ecli.fone2))) ' +
    N'else '''' end as Fone';

DECLARE @deCelular nvarchar(max) =
    N'isnull(ecli.dddcel,'''')+isnull(ecli.FONECEL,'''') as Celular';
DECLARE @paraCelular nvarchar(max) =
    N'/* script 60: so com numero (minimo 7) */ ' +
    N'case when len(ltrim(rtrim(isnull(convert(varchar(30), ecli.FONECEL), '''')))) >= 7 ' +
    N'then ltrim(rtrim(isnull(convert(varchar(10), ecli.dddcel), ''''))) + ltrim(rtrim(convert(varchar(30), ecli.FONECEL))) ' +
    N'else '''' end as Celular';

DECLARE @procs TABLE (nome sysname PRIMARY KEY, def nvarchar(max));
INSERT INTO @procs (nome, def)
SELECT o.name, m.definition
FROM sys.objects o
JOIN sys.sql_modules m ON m.object_id = o.object_id
WHERE o.type = 'P'
  AND o.name LIKE 'SP[_]FIKON[_]%CLIENTE%'
  AND o.name NOT LIKE '%[_]BKP%'
  AND CHARINDEX(@deFone, m.definition) > 0;

SELECT nome AS PROCEDURE_ENCONTRADA,
       (LEN(def) - LEN(REPLACE(def, @deFone, N''))) / LEN(@deFone) AS QTD_FONE,
       (LEN(def) - LEN(REPLACE(def, @deCelular, N''))) / LEN(@deCelular) AS QTD_CELULAR,
       CASE WHEN CHARINDEX(N'script 60', def) > 0 THEN 'ja alterada' ELSE 'sera alterada' END AS ACAO
FROM @procs;

DECLARE @nome sysname, @def nvarchar(max), @sql nvarchar(max), @bkp sysname;
DECLARE cr CURSOR LOCAL FAST_FORWARD FOR SELECT nome, def FROM @procs;
OPEN cr;
FETCH NEXT FROM cr INTO @nome, @def;
WHILE @@FETCH_STATUS = 0
BEGIN
    IF CHARINDEX(N'script 60', @def) > 0
        PRINT @nome + ': ja esta na versao do script 60.';
    ELSE IF CHARINDEX(@deCelular, @def) = 0
        PRINT @nome + ': expressao do celular nao encontrada. NADA alterado nesta procedure.';
    ELSE
    BEGIN
        SET @bkp = @nome + N'_BKP60';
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
            SET @sql = REPLACE(@def, @deFone, @paraFone);
            SET @sql = REPLACE(@sql, @deCelular, @paraCelular);
            SET @sql = STUFF(@sql, PATINDEX(N'%CREATE%PROC%', @sql), LEN(N'CREATE'), N'ALTER');
            EXEC sys.sp_executesql @sql;
            PRINT @nome + ': alterada (script 60). Copia: ' + @bkp + '.';
        END
    END
    FETCH NEXT FROM cr INTO @nome, @def;
END
CLOSE cr;
DEALLOCATE cr;
GO

/* Conferência: procedures com a versão do script 60 e se ainda sobrou expressão antiga. */
SELECT o.name AS PROCEDURE_,
       CASE WHEN CHARINDEX(N'script 60', m.definition) > 0 THEN 'OK - script 60' ELSE 'SEM script 60' END AS VERSAO,
       CASE WHEN CHARINDEX(N'isnull(isnull(ecli.dddfone1,ecli.dddfone2),'''')', m.definition) > 0 THEN 'SIM' ELSE 'nao' END AS AINDA_TEM_EXPRESSAO_ANTIGA
FROM sys.objects o
JOIN sys.sql_modules m ON m.object_id = o.object_id
WHERE o.type = 'P' AND o.name LIKE 'SP[_]FIKON[_]%CLIENTE%' AND o.name NOT LIKE '%[_]BKP%';
GO

/* Teste da regra nova (só leitura): como fica o telefone de alguns clientes que hoje iriam só com o DDD. */
SELECT TOP 20 e.CODCLI,
       isnull(isnull(e.dddfone1,e.dddfone2),'')+isnull(isnull(e.fone1,e.fone2),'') AS FONE_ANTES,
       case when len(ltrim(rtrim(isnull(convert(varchar(30), e.fone1), '')))) >= 7
            then ltrim(rtrim(isnull(convert(varchar(10), e.dddfone1), ''))) + ltrim(rtrim(convert(varchar(30), e.fone1)))
            when len(ltrim(rtrim(isnull(convert(varchar(30), e.fone2), '')))) >= 7
            then ltrim(rtrim(isnull(nullif(ltrim(rtrim(convert(varchar(10), e.dddfone2))), ''), isnull(convert(varchar(10), e.dddfone1), '')))) + ltrim(rtrim(convert(varchar(30), e.fone2)))
            else '' end AS FONE_DEPOIS
FROM CAD_ENDCLI e
WHERE e.CODEND = 0
  AND len(isnull(isnull(e.dddfone1,e.dddfone2),'')+isnull(isnull(e.fone1,e.fone2),'')) BETWEEN 1 AND 3;
