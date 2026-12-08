-- an example game structure
--   this shows a pattern for running games, a game thread is responsible for the game logic
--   it offers a request/response API to join a game, but mostly communicates via websockets
--   
--   an http server handles simple static queries locally, has websockets enabled and serves the API
--   within the game thread, coroutines are used to express game logic in a linear way.
--   see game_controller:game_coroutine()
--   
--   rascal examples/example_game.lua [port]  serve until stopped (default 8083), then open it in a browser

local http = require('rascal.http')
local services = require('rascal.services')
local threads = require('rascal.threads')

local test = arg[1] == '--test'
local port = (tonumber(arg[1])) or 8083
local static_directory = (arg[0]:match('^(.*)/[^/]*$') or '.') .. '/example_game/'

if test then
	return
end

-- the game thread, which owns all running games ------------------------------------------------------

threads.start(function ()
	local crypto = require('rascal.crypto')
	local messaging = require('rascal.messaging')
	local services = require('rascal.services')
	
	-- connect to the outgoing websocket communication service
	local websockets = services.connect('websockets.push')
	
	------------------------------------------------------
	local lobby_controller = {}		-- singleton
	local game_controller = class()	-- one instance per game with 3 players
	
	local sessions = weak()
	local lobby_queue = list()
	
	-- join a player to the lobby, issuing a session ID
	function lobby_controller:join_lobby()
		local session_id = crypto.random_token(32)
		local session = {
			connected = false,			-- websocket is not yet connected
			game = false,					-- not started a game yet
			send = function (self, type, data)
				websockets:send(session_id, {
					type = type,
					data = data or {},
				})
			end
		}
		sessions[session_id] = session
		lobby_queue:push(session)
		return { session_id = session_id }
	end
	
	-- confirm if a session id is valid and should be allowed a websocket
	function lobby_controller:is_valid_session_id(session_id)
		return sessions[session_id] and not sessions[session_id].ended
	end
	
	function lobby_controller:launch_game_when_ready()
		-- check if we have 3 connected players in the lobby, ready to start a game
		local ready_players = lobby_queue:select(function (session)
			return session.connected
		end)
		-- show everyone in the lobby how many players are ready to go
		ready_players:with_each(function (session)
			session:send('state_lobby', { count = #ready_players })
		end)
		
		if #ready_players < 3 then
			return
		end

		-- only take the first 3 ready players
		while #ready_players > 3 do
			ready_players[#ready_players] = nil
		end
		-- remove these players from the lobby queue
		lobby_queue:remove_where(function (session)
			return ready_players:contains(session)
		end)
		-- launch their game
		local game = game_controller(ready_players)
		loop:schedule(game.game_coroutine, game)
	end

	services.serve('lobby.api', 'REP', {
		join_lobby = '-> session_id:string',
		is_valid_session_id = 'session_id:string -> valid:boolean',
	}, lobby_controller)
	
	------------------------------------------------------
	
	function game_controller:init(player_sessions)
		self.sessions = player_sessions
		self.state = 'waiting'
		-- assign all players names, and let them know who is left and right of them
		local names = { 'The Good', 'The Bad', 'The Ugly' }
		for i, name in ipairs(names) do
			self.sessions[i].name = name
			self.sessions[i].facing = 0
			self.sessions[i].right = self.sessions[(i % 3) + 1]
			self.sessions[i].right.left = self.sessions[i]
		end
		self.sessions:with_each(function (session)
			session.game = self
			session:send('set_names', {
				name = session.name,
				left = session.left.name,
				right = session.right.name,
			})
		end)
	end
	
	function game_controller:player_message(session, message)
		-- echo last cursor position to the other players
		if message.type == 'facing' and self.state == 'waiting' then
			self.sessions:with_each(function (other_session)
				if other_session.left == session then
					other_session:send('facing', { character = 1, facing = message.facing })
				elseif other_session.right == session then
					other_session:send('facing', { character = 2, facing = message.facing })
				end
			end)
		end
		-- track and echo the chosen target for firing (if not already tracked, or round over)
		if message.type == 'fire' and self.state == 'draw' and not session.fired then
			session.facing = message.facing
			session.fired = true
			session:send('freeze', { facing = message.facing, fired = true })
			self.sessions:with_each(function (other_session)
				if other_session.left == session then
					other_session:send('facing', { character = 1, facing = message.facing, fired = true })
				elseif other_session.right == session then
					other_session:send('facing', { character = 2, facing = message.facing, fired = true })
				end
			end)
			loop:resume(self)
		end
	end
	
	function game_controller:send_all(type, data)
		self.sessions:with_each(function (session)
			session:send(type, data)
		end)
	end
	
	function game_controller:game_coroutine()
		-- pause so the players can see the required number is ready in the lobby before the UI updates
		coroutine.yield(1000 * 2)
		-- show that a standoff has begun
		self:send_all('state_standoff', {})
		
		-- 3 countdown messages
		local messages = list({ 'Get ready son', 'Wait until they say draw', 'I\'m watching you', 'Steady' })
		
		for i = 1, 3 do
			coroutine.yield(1000 * 3)
			local index = math.random(1, #messages)
			self:send_all('ready_message', { text = messages[index] })
			messages:remove(index)
		end

		-- randomised additional wait time
		coroutine.yield(math.random(1000, 4000))
		-- give the message to draw
		self.state = 'draw'
		self:send_all('action_draw', {})
		local draw_time = messaging.utc_time()

		-- wait for at least one shot to come in
		loop:suspend(self) -- suspend this coroutine until woken by a player message

		-- wait for at least a full second since giving the command to fire
		local now = messaging.utc_time()
		if now - draw_time < 1 then
			coroutine.yield((1 - (now - draw_time)) * 1000)
		end
		
		-- times up, freeze and show the outcome
		self.state = 'done'
		-- check who's dead
		self.sessions:with_each(function (session)
			session:send('freeze', { facing = session.facing })
			if session.fired then
				if session.facing < 0.3 then
					session.left.dead = true
				elseif session.facing > 0.7 then
					session.right.dead = true
				end
			end
		end)
		
		-- send a message to each session about who is dead
		self.sessions:with_each(function (session)
			session:send('dead', { session.dead or false, session.left.dead or false, session.right.dead or false })
		end)
		
		coroutine.yield(1000 * 2)
		self:send_all('ready_message', { text = 'I guess thats how it played out' })
		coroutine.yield(1000 * 5)
		self:send_all('state_home', {})
		
	end
	
	------------------------------------------------------
	
	local websocket_controller = {}
	services.serve('game.socket', 'PULL', {
		opened = 'name:string, context:*',
		message = 'name:string, context:*, message:*',
		closed = 'name:string, context:*, code:number',
	}, websocket_controller)
	
	function websocket_controller:opened(name, context)
		local session = sessions[name]
		if session then
			session.connected = true
			lobby_controller:launch_game_when_ready()
		else
			websockets:disconnect(name)
		end
	end

	function websocket_controller:message(name, context, message)
		local session = sessions[name]
		if session and session.game then
			session.game:player_message(session, message)
		end
	end

	function websocket_controller:closed(name, context)
		local session = sessions[name]
		if session then
			session.connected = false
		end
	end

end)

-- the http server ----------------------------------------------------------------------------
local server = http.server({ websockets = 'websockets.push' })
server:handle(http.static(static_directory))
server:listen('tcp://*:' .. port)

-- serve the synchronous API
local lobby_api = services.connect('lobby.api', DEALER)
server:equal('/api/join_lobby', function (request)
	return http.json(lobby_api:join_lobby())
end)

-- connect a websocket to the game on request, if it has a valid session ID
server:equal('/api/socket', function (request)
	local session_id = request.vars.session_id
	if lobby_api:is_valid_session_id(session_id) then
		return http.websocket({ name = session_id, service = 'game.socket' })
	end
end)

