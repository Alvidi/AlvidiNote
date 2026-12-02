---
{
  "archived": false,
  "created": "2026-12-01T10:00:00.000Z",
  "id": "ejbase0001",
  "order": 1,
  "parent": "ejpagina01",
  "schema": [
    {
      "id": "partida",
      "name": "Partida",
      "type": "title"
    },
    {
      "id": "fecha",
      "name": "Fecha",
      "type": "date"
    },
    {
      "id": "resultado",
      "name": "Resultado",
      "options": [
        {
          "color": "green",
          "name": "Victoria"
        },
        {
          "color": "red",
          "name": "Derrota"
        },
        {
          "color": "yellow",
          "name": "Empate"
        }
      ],
      "type": "select"
    },
    {
      "id": "facciones",
      "name": "Facciones",
      "options": [
        {
          "color": "brown",
          "name": "Orcos"
        },
        {
          "color": "blue",
          "name": "Elfos"
        }
      ],
      "type": "multi_select"
    },
    {
      "id": "puntos",
      "name": "Puntos",
      "type": "number"
    },
    {
      "id": "grabada",
      "name": "Grabada",
      "type": "checkbox"
    }
  ],
  "title": "Partidas",
  "type": "database",
  "updated": "2026-12-01T10:00:00.000Z",
  "view": {
    "kind": "table"
  }
}
---


