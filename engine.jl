@use "github.com/jkroso/Prospects.jl" @def
@use "github.com/jkroso/JSON.jl" json parse_json
@use SHA: sha256
@use "./model" GlbData LintIssue PlanResult parse_glb_data parse_plan_result

const WORKER_DIR = joinpath(@__DIR__, "worker")
const WORKER_SCRIPT = joinpath(WORKER_DIR, "worker.mjs")
const MAX_COMPILE_CACHE = 128
const MAX_GLB_CACHE = 32
const MAX_RESTARTS = 2

@def mutable struct WorkerState
  proc::Any = nothing
  next_id::Int = 0
end

@def mutable struct CoalesceSlot
  source::String = ""
  callback::Any = nothing
  runner::Any = nothing
  active::Bool = false
  dirty::Bool = false
end

const WORKER = WorkerState()
const WORKER_LOCK = ReentrantLock()
const CACHE_LOCK = ReentrantLock()
const JOBS_LOCK = ReentrantLock()
const INSTALLING_DEPS = Threads.Atomic{Bool}(false)

const COMPILE_CACHE = Dict{String,PlanResult}()
const COMPILE_ORDER = String[]
const GLB_CACHE = Dict{String,GlbData}()
const GLB_ORDER = String[]

const COMPILE_JOBS = Dict{Any,CoalesceSlot}()
const GLB_JOBS = Dict{Any,CoalesceSlot}()

find_js_runtime() = begin
  candidates = (
    Sys.which("node"),
    "/opt/homebrew/bin/node",
    "/usr/local/bin/node",
    Sys.which("bun"),
    joinpath(homedir(), ".bun", "bin", "bun"),
  )
  for c in candidates
    c !== nothing && isfile(c) && return c
  end
  nothing
end

find_package_manager() = begin
  candidates = (
    (Sys.which("npm"), ["install"]),
    ("/opt/homebrew/bin/npm", ["install"]),
    ("/usr/local/bin/npm", ["install"]),
    (Sys.which("bun"), ["install"]),
    (joinpath(homedir(), ".bun", "bin", "bun"), ["install"]),
  )
  for (bin, args) in candidates
    bin !== nothing && isfile(bin) && return (bin, args)
  end
  nothing
end

deps_installed() =
  isdir(joinpath(WORKER_DIR, "node_modules", "@chanmeng666", "archlang")) &&
  isdir(joinpath(WORKER_DIR, "node_modules", "@chanmeng666", "archlang-3d"))

running() = begin
  proc = WORKER.proc
  proc !== nothing && try process_running(proc) catch; false end
end

close_proc!(proc) = begin
  proc === nothing && return
  try close(proc.in) catch end
  try
    process_running(proc) && kill(proc)
  catch end
  try close(proc) catch end
end

stop_worker!() = lock(WORKER_LOCK) do
  close_proc!(WORKER.proc)
  WORKER.proc = nothing
  nothing
end

ensure_worker!() = begin
  running() && return WORKER.proc
  close_proc!(WORKER.proc)
  WORKER.proc = nothing
  rt = find_js_runtime()
  rt === nothing && error("No Node.js or Bun runtime found in PATH or standard locations")
  deps_installed() || error("ArchLang worker dependencies are not installed in $WORKER_DIR")
  isfile(WORKER_SCRIPT) || error("ArchLang worker script not found at $WORKER_SCRIPT")
  proc = open(pipeline(`$rt $WORKER_SCRIPT`, stderr=devnull), "r+")
  WORKER.proc = proc
  proc
end

call_worker(op::AbstractString, payload::AbstractDict=Dict{String,Any}()) = lock(WORKER_LOCK) do
  attempts = 0
  while true
    proc = ensure_worker!()
    WORKER.next_id += 1
    req_id = WORKER.next_id
    req = Dict{String,Any}("id" => req_id, "op" => String(op))
    for (k, v) in payload
      req[String(k)] = v
    end
    got_response = false
    resp_ok = false
    resp_data = nothing
    resp_err = ""
    try
      write(proc, json(req), '\n')
      flush(proc)
      while !eof(proc)
        raw = readline(proc)
        isempty(raw) && continue
        resp = parse_json(raw)
        resp isa AbstractDict || continue
        rid = get(resp, "id", nothing)
        rid isa Real && round(Int, Float64(rid)) == req_id || continue
        got_response = true
        resp_ok = get(resp, "ok", false) == true
        resp_data = get(resp, "data", nothing)
        resp_err = string(get(resp, "error", "ArchLang worker error"))
        break
      end
    catch
      got_response = false
    end
    if got_response
      return resp_ok ? resp_data : error(resp_err)
    end
    close_proc!(WORKER.proc)
    WORKER.proc = nothing
    attempts += 1
    attempts > MAX_RESTARTS && error("ArchLang worker died unexpectedly during '$op' after $MAX_RESTARTS restarts")
  end
end

source_hash(source::AbstractString) = bytes2hex(sha256(source))

cache_get(cache::Dict, key::String) = lock(CACHE_LOCK) do
  get(cache, key, nothing)
end

cache_put!(cache::Dict, order::Vector{String}, max_size::Int, key::String, val) = lock(CACHE_LOCK) do
  if !haskey(cache, key)
    push!(order, key)
    while length(order) > max_size
      evict = popfirst!(order)
      delete!(cache, evict)
    end
  end
  cache[key] = val
  val
end

clear_caches!() = lock(CACHE_LOCK) do
  empty!(COMPILE_CACHE)
  empty!(COMPILE_ORDER)
  empty!(GLB_CACHE)
  empty!(GLB_ORDER)
  nothing
end

ping_sync() = call_worker("ping")

compile_sync(source::AbstractString; options=nothing)::PlanResult = begin
  src = String(source)
  key = source_hash(src)
  if options === nothing
    cached = cache_get(COMPILE_CACHE, key)
    cached !== nothing && return cached
  end
  payload = Dict{String,Any}("source" => src)
  options !== nothing && (payload["options"] = options)
  data = call_worker("compile", payload)
  res = parse_plan_result(data)
  options === nothing && cache_put!(COMPILE_CACHE, COMPILE_ORDER, MAX_COMPILE_CACHE, key, res)
  res
end

glb_cache_key(src::AbstractString, roof::Bool) = source_hash(src) * (roof ? ":roof" : ":open")

compile_glb_data_sync(source::AbstractString; roof::Bool=false)::GlbData = begin
  src = String(source)
  key = glb_cache_key(src, roof)
  cached = cache_get(GLB_CACHE, key)
  cached !== nothing && return cached
  payload = Dict{String,Any}("source" => src, "options" => Dict{String,Any}("roof" => roof))
  data = call_worker("compile_glb", payload)
  glb = parse_glb_data(data)
  cache_put!(GLB_CACHE, GLB_ORDER, MAX_GLB_CACHE, key, glb)
  glb
end

compile_glb_sync(source::AbstractString; roof::Bool=false)::Vector{UInt8} =
  compile_glb_data_sync(source; roof=roof).bytes

export_file_sync(source::AbstractString, path::AbstractString, format::Union{AbstractString,Symbol}; roof::Bool=true) = begin
  fmt = lowercase(String(format))
  payload = Dict{String,Any}(
    "source" => String(source),
    "path" => abspath(String(path)),
    "format" => fmt,
  )
  fmt == "glb" && (payload["options"] = Dict{String,Any}("roof" => roof))
  call_worker("export", payload)
end

finish_sync(source::AbstractString) = begin
  data = call_worker("finish", Dict{String,Any}("source" => String(source)))
  (
    source = String(get(data, "source", source)),
    changed = Bool(get(data, "changed", false)),
    changes_count = round(Int, Float64(get(data, "changes_count", 0))),
  )
end

deliver_callback(cb, val, err) = begin
  cb === nothing && return
  if applicable(cb, val, err)
    cb(val, err)
  elseif applicable(cb, val)
    cb(val)
  end
end

safe_deliver(cb, val, err) = try
  deliver_callback(cb, val, err)
catch e
  @warn "ArchLang async callback failed" exception=(e, catch_backtrace())
end

enqueue_job!(jobs::Dict{Any,CoalesceSlot}, key, source::AbstractString, on_done, runner, fallback_on_err) = begin
  launch = lock(JOBS_LOCK) do
    slot = get!(jobs, key) do; CoalesceSlot() end
    slot.source = String(source)
    slot.callback = on_done
    slot.runner = runner
    slot.dirty = true
    if slot.active
      false
    else
      slot.active = true
      true
    end
  end
  launch || return nothing
  Threads.@spawn begin
    released = false
    try
      while true
        src, cb, run_fn = lock(JOBS_LOCK) do
          slot = jobs[key]
          if !slot.dirty
            slot.active = false
            slot.callback = nothing
            slot.runner = nothing
            slot.source = ""
            delete!(jobs, key)
            released = true
            return (nothing, nothing, nothing)
          end
          slot.dirty = false
          (slot.source, slot.callback, slot.runner)
        end
        src === nothing && break
        val = nothing
        err = nothing
        try
          val = run_fn(src)
        catch e
          err = e
          val = fallback_on_err(e)
        end
        superseded = lock(JOBS_LOCK) do
          jobs[key].dirty
        end
        superseded || safe_deliver(cb, val, err)
      end
    finally
      if !released
        lock(JOBS_LOCK) do
          slot = get(jobs, key, nothing)
          if slot !== nothing
            slot.active = false
            if !slot.dirty
              slot.callback = nothing
              slot.runner = nothing
              slot.source = ""
              delete!(jobs, key)
            end
          end
        end
      end
    end
  end
  nothing
end

worker_error_result(e) = PlanResult(
  ok = false,
  diagnostics = [LintIssue(severity = :error, code = "E_WORKER", message = sprint(showerror, e))],
)

request_compile!(on_done::Function, key, source::AbstractString) =
  enqueue_job!(COMPILE_JOBS, key, source, on_done, compile_sync, worker_error_result)
request_compile!(key, source::AbstractString, on_done::Function) =
  enqueue_job!(COMPILE_JOBS, key, source, on_done, compile_sync, worker_error_result)

request_glb!(on_done::Function, key, source::AbstractString; roof::Bool=false) =
  enqueue_job!(GLB_JOBS, key, source, on_done, src -> compile_glb_sync(src; roof=roof), _ -> nothing)
request_glb!(key, source::AbstractString, on_done::Function; roof::Bool=false) =
  enqueue_job!(GLB_JOBS, key, source, on_done, src -> compile_glb_sync(src; roof=roof), _ -> nothing)

request_glb_data!(on_done::Function, key, source::AbstractString; roof::Bool=false) =
  enqueue_job!(GLB_JOBS, key, source, on_done, src -> compile_glb_data_sync(src; roof=roof), _ -> nothing)
request_glb_data!(key, source::AbstractString, on_done::Function; roof::Bool=false) =
  enqueue_job!(GLB_JOBS, key, source, on_done, src -> compile_glb_data_sync(src; roof=roof), _ -> nothing)

install_env_path(bin::AbstractString) = begin
  dirs = String[dirname(bin)]
  rt = find_js_runtime()
  rt !== nothing && !(dirname(rt) in dirs) && push!(dirs, dirname(rt))
  existing = get(ENV, "PATH", "")
  isempty(existing) ? join(dirs, ":") : join(dirs, ":") * ":" * existing
end

install_deps_async!(on_done) = begin
  if Threads.atomic_cas!(INSTALLING_DEPS, false, true) != false
    Threads.@spawn safe_deliver(on_done, false, "Dependency installation is already in progress")
    return nothing
  end
  Threads.@spawn begin
    ok = false
    msg = ""
    try
      pm = find_package_manager()
      if pm === nothing
        msg = "No npm or bun found in PATH or standard locations"
      else
        bin, args = pm
        io = IOBuffer()
        try
          cmd = addenv(Cmd(`$bin $args`; dir = WORKER_DIR), "PATH" => install_env_path(bin))
          proc = run(pipeline(ignorestatus(cmd), stdout = io, stderr = io))
          ok = success(proc) && deps_installed()
        catch e
          println(io, sprint(showerror, e))
          ok = false
        end
        msg = String(take!(io))
      end
    finally
      INSTALLING_DEPS[] = false
    end
    safe_deliver(on_done, ok, msg)
  end
  nothing
end

__init__() = atexit(stop_worker!)

export find_js_runtime, deps_installed, running, stop_worker!, clear_caches!,
       ping_sync, compile_sync, compile_glb_sync, compile_glb_data_sync,
       export_file_sync, finish_sync, request_compile!, request_glb!,
       request_glb_data!, install_deps_async!
