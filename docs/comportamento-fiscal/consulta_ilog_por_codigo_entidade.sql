-- ACAL (Engine / PostgreSQL) - histórico (ilog) de um cadastro de ENTIDADE pelo código.
-- Serve para cliente, fornecedor, funcionário, vendedor etc. Só leitura.
-- Troque o código na linha marcada. A comparação ignora maiúsculas e espaços nas pontas.
-- Mostra: quando, quem, por qual tela/rotina (origem), em que classe estava e o que mudou (antes -> depois).

WITH alvo AS (
    SELECT e.chave, e.codigo, e.nome, e.classe
      FROM entidade e
     WHERE upper(trim(e.codigo)) = upper(trim('C485968'))   -- <<< código da pessoa
)
SELECT a.codigo,
       a.chave,
       l.idate                                      AS data,
       l.ihour                                      AS hora,
       CASE l.itype
            WHEN -1898145932 THEN 'INCLUSÃO'
            WHEN -1898145929 THEN 'ALTERAÇÃO'
            ELSE 'TIPO ' || l.itype
       END                                          AS operacao,
       u.iname                                      AS usuario,
       l.iclass                                     AS classe_no_momento,
       l.ireferrer                                  AS origem,
       l.ifieldnames                                AS campos,
       l.ibeforevalues                              AS antes,
       l.iaftervalues                               AS depois,
       l.iversion                                   AS versao
  FROM alvo a
  JOIN ilog l
    ON l.ikey = a.chave
   AND lower(l.itablename) = 'entidade'
  LEFT JOIN igroupuser u
    ON u.ikey = l.iuser
 ORDER BY l.iversion;
