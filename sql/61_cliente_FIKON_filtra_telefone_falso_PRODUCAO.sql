/*
  61 - Cliente enviado à FIKON: telefone e celular falsos não são enviados  -  11/12/2026
  Base: PRODUÇÃO (SQLPROD), banco dbgemco. Depende do script 60 (já em produção).

  Problema: o cadastro do Gemco tem telefones que não são números reais (0000000000, 8599999999, 85988888888,
  85323232323, 8500, ...). A integração copiava para a FIKON. Na ACAL eram 7.916 telefones e 780 celulares,
  que foram limpos lá; sem este filtro, voltariam a cada atualização do cliente no Gemco.

  O que faz:
    1. Cria a função dbo.FN_FIKON_TELEFONE_VALIDO(@tel): devolve o telefone como veio, ou '' quando ele não é
       real. Conta só os dígitos, sem os zeros da frente. É falso quando: não sobra dígito; todos os dígitos são
       iguais; tem menos de 8 dígitos; os 8 últimos são iguais; os 8 últimos alternam dois dígitos; os 8 últimos
       são sequência (12345678, 87654321, 23456789, 98765432). Texto com letras e números passa como está.
       Mais de 11 dígitos (dois números no campo ou estrangeiro) passa como está; +55 do Brasil tira o 55 e segue.
    2. Nas procedures SP_FIKON_INSERT_CLIENTE e SP_FIKON_INSERT_CLIENTE_CARGA (versão do script 60), envolve as
       expressões de Fone e Celular com a função. Guarda as cópias <nome>_BKP61 antes.
  Segurança: só altera a procedure que tiver as expressões do script 60 exatamente; se já tiver 'script 61', pula.
  Como rodar: no SSMS, conectado na PRODUÇÃO, banco dbgemco, executar o script INTEIRO (F5). Rodar antes no DEV.
  Para voltar atrás: abrir a cópia _BKP61, trocar o nome pelo original e executar como ALTER.
*/
SET NOCOUNT ON;
GO

IF OBJECT_ID('dbo.FN_FIKON_TELEFONE_VALIDO') IS NOT NULL
    DROP FUNCTION dbo.FN_FIKON_TELEFONE_VALIDO;
GO

CREATE FUNCTION dbo.FN_FIKON_TELEFONE_VALIDO (@tel varchar(60))
RETURNS varchar(60)
AS
BEGIN
    /* script 61: '' quando o telefone não é real; senão o próprio telefone */
    IF @tel IS NULL OR LTRIM(RTRIM(@tel)) = ''
        RETURN '';

    DECLARE @digitos varchar(60) = '';
    DECLARE @temLetra bit = 0;
    DECLARE @posicao int = 1;
    DECLARE @caractere char(1);

    WHILE @posicao <= LEN(@tel)
    BEGIN
        SET @caractere = SUBSTRING(@tel, @posicao, 1);
        IF @caractere LIKE '[0-9]'
            SET @digitos = @digitos + @caractere;
        ELSE IF @caractere LIKE '[A-Za-z]'
            SET @temLetra = 1;
        SET @posicao = @posicao + 1;
    END

    IF @temLetra = 1 AND @digitos <> ''
        RETURN @tel; /* texto livre com número: passa como está */

    WHILE LEFT(@digitos, 1) = '0'
        SET @digitos = SUBSTRING(@digitos, 2, 60);

    IF @digitos = ''
        RETURN '';
    IF REPLICATE(LEFT(@digitos, 1), LEN(@digitos)) = @digitos
        RETURN '';
    IF LEN(@digitos) > 11
    BEGIN
        /* dois números no campo ou estrangeiro: passa como está; +55 do Brasil (12 ou 13 dígitos): tira o 55 */
        IF LEN(@digitos) > 13 OR LEFT(@digitos, 2) <> '55'
            RETURN @tel;
        SET @digitos = SUBSTRING(@digitos, 3, 60);
    END
    IF LEN(@digitos) < 8
        RETURN '';

    DECLARE @finais varchar(8) = RIGHT(@digitos, 8);
    IF REPLICATE(LEFT(@finais, 1), 8) = @finais
        RETURN '';
    IF LEFT(@finais, 1) <> SUBSTRING(@finais, 2, 1) AND REPLICATE(LEFT(@finais, 2), 4) = @finais
        RETURN '';
    IF @finais IN ('12345678', '87654321', '23456789', '98765432')
        RETURN '';

    RETURN @tel;
END
GO

/* Teste da função (esperado: '' nos falsos e o próprio número nos reais). */
SELECT v.tel, dbo.FN_FIKON_TELEFONE_VALIDO(v.tel) AS RESULTADO, v.esperado
FROM (VALUES ('0000000000', ''), ('9999999999', ''), ('8599999999', ''), ('85988888888', ''), ('8500000000', ''),
             ('85323232323', ''), ('8500', ''), ('085   22143', ''), ('12345678', ''),
             ('8532325245', '8532325245'), ('85987253382', '85987253382'), ('08532872337', '08532872337'),
             ('85 FALAR C/ ANA', '85 FALAR C/ ANA'), ('', ''), (NULL, ''),
             ('85 3214-5678 / 85 99999-9999', '85 3214-5678 / 85 99999-9999'), ('351911111111', '351911111111'),
             ('+55 85 99999-9999', '')) v(tel, esperado);
GO

SET XACT_ABORT ON;
GO

DECLARE @deFoneIni nvarchar(max) = N'/* script 60: so com numero (minimo 7); telefone 1, senao telefone 2 */ case';
DECLARE @paraFoneIni nvarchar(max) = N'/* script 61: sem telefone falso */ dbo.FN_FIKON_TELEFONE_VALIDO(/* script 60: so com numero (minimo 7); telefone 1, senao telefone 2 */ case';
DECLARE @deFoneFim nvarchar(max) = N'else '''' end as Fone';
DECLARE @paraFoneFim nvarchar(max) = N'else '''' end) as Fone';
DECLARE @deCelIni nvarchar(max) = N'/* script 60: so com numero (minimo 7) */ case';
DECLARE @paraCelIni nvarchar(max) = N'/* script 61: sem telefone falso */ dbo.FN_FIKON_TELEFONE_VALIDO(/* script 60: so com numero (minimo 7) */ case';
DECLARE @deCelFim nvarchar(max) = N'else '''' end as Celular';
DECLARE @paraCelFim nvarchar(max) = N'else '''' end) as Celular';

DECLARE @procs TABLE (nome sysname PRIMARY KEY, def nvarchar(max));
INSERT INTO @procs (nome, def)
SELECT o.name, m.definition
FROM sys.objects o
JOIN sys.sql_modules m ON m.object_id = o.object_id
WHERE o.type = 'P'
  AND o.name IN ('SP_FIKON_INSERT_CLIENTE', 'SP_FIKON_INSERT_CLIENTE_CARGA');

SELECT nome AS PROCEDURE_,
       (LEN(def) - LEN(REPLACE(def, @deFoneIni, N''))) / LEN(@deFoneIni) AS QTD_FONE_60,
       (LEN(def) - LEN(REPLACE(def, @deFoneFim, N''))) / LEN(@deFoneFim) AS QTD_FIM_FONE,
       (LEN(def) - LEN(REPLACE(def, @deCelIni, N''))) / LEN(@deCelIni) AS QTD_CEL_60,
       (LEN(def) - LEN(REPLACE(def, @deCelFim, N''))) / LEN(@deCelFim) AS QTD_FIM_CEL,
       CASE WHEN CHARINDEX(N'script 61', def) > 0 THEN 'ja alterada' ELSE 'sera alterada' END AS ACAO
FROM @procs;

DECLARE @nome sysname, @def nvarchar(max), @sql nvarchar(max), @bkp sysname;
DECLARE @qFoneIni int, @qFoneFim int, @qCelIni int, @qCelFim int;
DECLARE cr CURSOR LOCAL FAST_FORWARD FOR SELECT nome, def FROM @procs;
OPEN cr;
FETCH NEXT FROM cr INTO @nome, @def;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @qFoneIni = (LEN(@def) - LEN(REPLACE(@def, @deFoneIni, N''))) / LEN(@deFoneIni);
    SET @qFoneFim = (LEN(@def) - LEN(REPLACE(@def, @deFoneFim, N''))) / LEN(@deFoneFim);
    SET @qCelIni = (LEN(@def) - LEN(REPLACE(@def, @deCelIni, N''))) / LEN(@deCelIni);
    SET @qCelFim = (LEN(@def) - LEN(REPLACE(@def, @deCelFim, N''))) / LEN(@deCelFim);

    IF CHARINDEX(N'script 61', @def) > 0
        PRINT @nome + ': ja esta na versao do script 61.';
    ELSE IF CHARINDEX(N'script 60', @def) = 0 OR @qFoneIni = 0 OR @qFoneIni <> @qFoneFim OR @qCelIni = 0 OR @qCelIni <> @qCelFim
        PRINT @nome + ': expressoes do script 60 nao conferem. NADA alterado nesta procedure.';
    ELSE
    BEGIN
        SET @bkp = @nome + N'_BKP61';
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
            SET @sql = REPLACE(@def, @deFoneIni, @paraFoneIni);
            SET @sql = REPLACE(@sql, @deFoneFim, @paraFoneFim);
            SET @sql = REPLACE(@sql, @deCelIni, @paraCelIni);
            SET @sql = REPLACE(@sql, @deCelFim, @paraCelFim);
            SET @sql = STUFF(@sql, PATINDEX(N'%CREATE%PROC%', @sql), LEN(N'CREATE'), N'ALTER');
            EXEC sys.sp_executesql @sql;
            PRINT @nome + ': alterada (script 61). Copia: ' + @bkp + '.';
        END
    END
    FETCH NEXT FROM cr INTO @nome, @def;
END
CLOSE cr;
DEALLOCATE cr;
GO

/* Conferência */
SELECT o.name AS PROCEDURE_,
       CASE WHEN CHARINDEX(N'script 61', m.definition) > 0 THEN 'OK - script 61' ELSE 'SEM script 61' END AS VERSAO
FROM sys.objects o
JOIN sys.sql_modules m ON m.object_id = o.object_id
WHERE o.type = 'P' AND o.name IN ('SP_FIKON_INSERT_CLIENTE', 'SP_FIKON_INSERT_CLIENTE_CARGA');
