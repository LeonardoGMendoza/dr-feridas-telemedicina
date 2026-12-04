const express = require('express');
const http = require('http');
const { Server } = require('socket.io');
const cors = require('cors');

const app = express();
const server = http.createServer(app);

app.use(cors());
app.use(express.json());

const io = new Server(server, {
  cors: { origin: '*', methods: ['GET', 'POST'] },
});

// Tempo médio de cada atendimento (minutos) - usado para estimar a espera
const TEMPO_MEDIO_MIN = 10;

// Chave simples para liberar o painel do médico (defina MEDICO_KEY no Render)
const MEDICO_KEY = process.env.MEDICO_KEY || '';
if (!MEDICO_KEY) {
  console.warn('ATENCAO: MEDICO_KEY nao definida. Qualquer cliente pode se declarar medico.');
}

// Fila em memória (protótipo)
let filaPacientes = [];

function nomeCurto(nome = 'Paciente') {
  const partes = String(nome).trim().split(/\s+/);
  return partes.length > 1 ? `${partes[0]} ${partes[1][0]}.` : partes[0];
}

// Envia a fila para cada público com o nível de detalhe correto
function transmitirFila() {
  const total = filaPacientes.length;

  // MÉDICOS: fila completa (nome, motivo, triagem, id)
  io.to('medicos').emit('filaMedico', filaPacientes);

  // PACIENTES: só nome abreviado, sem motivo/triagem de ninguém e sem id
  const publica = filaPacientes.map((p, i) => ({
    posicao: i + 1,
    nome: nomeCurto(p.nome),
  }));
  io.emit('atualizacaoFila', { fila: publica, total, tempoMedioMin: TEMPO_MEDIO_MIN });

  // Cada paciente recebe a própria posição
  filaPacientes.forEach((p, i) => {
    io.to(p.id).emit('minhaPosicao', {
      posicao: i + 1,
      total,
      esperaMin: (i + 1) * TEMPO_MEDIO_MIN,
    });
  });
}

io.on('connection', (socket) => {
  console.log('Novo usuário conectado:', socket.id);
  socket.emit('atualizacaoFila', {
    fila: filaPacientes.map((p, i) => ({ posicao: i + 1, nome: nomeCurto(p.nome) })),
    total: filaPacientes.length,
    tempoMedioMin: TEMPO_MEDIO_MIN,
  });

  // Médico se identifica e passa a receber a fila completa
  socket.on('entrarComoMedico', (dados) => {
    if (MEDICO_KEY && (!dados || dados.chave !== MEDICO_KEY)) {
      socket.emit('acessoNegado');
      return;
    }
    socket.join('medicos');
    socket.data.medico = true;
    socket.emit('filaMedico', filaPacientes);
  });

  // Paciente entra na fila depois da triagem
  socket.on('entrarFila', (paciente) => {
    if (filaPacientes.some((p) => p.id === socket.id)) return;
    filaPacientes.push({
      id: socket.id,
      nome: paciente.nome,
      motivo: paciente.motivo || 'Não informado',
      triagem: paciente.triagem || '',
      entrada: new Date(),
    });
    console.log(`${paciente.nome} entrou na fila.`);
    transmitirFila();
  });

  // Paciente sai da fila por conta própria
  socket.on('sairFila', () => {
    filaPacientes = filaPacientes.filter((p) => p.id !== socket.id);
    transmitirFila();
  });

  // SÓ MÉDICO: chama o próximo
  socket.on('atenderProximo', (medicoNome) => {
    if (!socket.data.medico) return;
    if (filaPacientes.length === 0) return;

    const paciente = filaPacientes.shift();
    const salaVideo = `dr-feridas-${paciente.id}`;
    console.log(`Paciente ${paciente.nome} -> sala ${salaVideo}`);

    io.to(paciente.id).emit('suaVez', { medico: medicoNome, salaVideo });
    socket.emit('entrarNaSalaMedico', { salaVideo, pacienteNome: paciente.nome });

    // A fila anda para todos os pacientes que ficaram
    transmitirFila();
  });

  socket.on('disconnect', () => {
    console.log('Usuário desconectado:', socket.id);
    const tamanho = filaPacientes.length;
    filaPacientes = filaPacientes.filter((p) => p.id !== socket.id);
    if (filaPacientes.length !== tamanho) transmitirFila();
  });
});

app.get('/', (req, res) => {
  res.send('API Pronto-Socorro Online Dr. Feridas operando com sucesso!');
});

const PORT = process.env.PORT || 3000;
server.listen(PORT, () => console.log(`Servidor rodando na porta ${PORT}`));
