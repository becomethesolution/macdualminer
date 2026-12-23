// vh22-headless: a command-line front end for the Walled Garden Hasher's engine and pool client
// (github.com/aelder/walled-garden-hasher, GPL-3.0-or-later).
//
// Written for MacDualMiner (github.com/becomethesolution/macdualminer) and licensed like the tree it is
// compiled into, GPL-3.0-or-later. scripts/build-app.sh copies this file to tools/headless.cpp in a pinned
// checkout of that project and compiles it with the project's engine (src/) and stratum client (net/).
//
// The project's own program, vh22-top, is a full-screen terminal interface: it needs a terminal and takes
// the pool and payout address from its own screens. This front end takes everything from arguments and
// prints plain status lines, so another program can start it and read its output. The mining loop is
// Engine::loop from ui/vh22top.cpp; nothing in the engine or the pool client is changed.
//
//   vh22-headless --host na.luckpool.net --port 3956 --user R...address.worker --threads 14
//
// Output (line buffered):
//   pool: connecting to na.luckpool.net
//   pool: mining
//   speed: 61.23 MH/s | VerusHash 2.3 | shares accepted 12 rejected 0 stale 0 | difficulty 524288
//   pool error: pool rejected this address: ...
#include "stratum.h"
#include "vh22/verushash.h"

#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <unistd.h>

#include <atomic>
#include <string>
#include <thread>
#include <vector>

#if defined(__APPLE__)
#include <pthread/qos.h>
#endif

using namespace vh22;

static std::atomic<uint64_t> g_hashes{0};
static std::atomic<bool> g_running{true};
static std::atomic<bool> g_hash_v2_3{false};
static std::atomic<int> g_failed_workers{0};

static double now_s()
{
	struct timeval tv;
	gettimeofday(&tv, nullptr);
	return (double)tv.tv_sec + (double)tv.tv_usec / 1e6;
}

static void on_signal(int) { g_running.store(false); }

// Engine::loop from ui/vh22top.cpp (the pool branch), with the counters this front end prints.
static void worker(stratum::Client *pool, int idx, int lanes, bool interactive_qos)
{
#if defined(__APPLE__)
	// vh22-top always asks for the highest class to stay on performance cores. Here it is opt-in
	// (--qos interactive): a miner another app runs in the background should not outrank that app.
	if (interactive_qos)
		pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
#else
	(void)interactive_qos;
#endif
	Hasher h(lanes);
	if (!h.valid()) {
		g_failed_workers.fetch_add(1);
		return;
	}
	const int n = h.lanes();

	// Separates this worker in the nonce space. It lands at header word 32 and must travel back with
	// any share, or the pool re-derives a different hash from the one we solved.
	const uint32_t tag = (uint32_t)(idx * 0x9E3779B1u) ^ (uint32_t)(now_s() * 1000.0);

	Template tpl;
	uint64_t serial = 0;
	uint32_t nonce = 0, high = 0;
	uint32_t target[8] = {0};
	while (g_running.load(std::memory_order_relaxed)) {
		const uint64_t live = pool->job_serial();
		if (!live) {
			// No minable work: the pool is down, reconnecting, or has not sent any.
			serial = 0;
			usleep(50000);
			continue;
		}
		if (live != serial) {
			stratum::Job j;
			if (!pool->current(j) || !j.valid) {
				usleep(20000);
				continue;
			}
			serial = j.serial;
			uint8_t pre[stratum::kFullBytes];
			j.build_preimage(pre);
			build_template(tpl, pre, stratum::kFullBytes);
			uint8_t ns[11];
			memcpy(ns, j.nonce_space, sizeof(ns));
			memcpy(ns + 7, &tag, 4);
			set_nonce_space(tpl, ns, sizeof(ns));
			h.reset(tpl);
			g_hash_v2_3.store(h.v2_3(), std::memory_order_relaxed);
			memcpy(target, j.target, sizeof(target));
			high = target[7];
			nonce = 0;
		}

		const HitMask hit = h.run_wave(nonce, high);
		if (hit) {
			for (int l = 0; l < n; ++l) {
				if (!((hit >> l) & 1))
					continue;
				if (!hash_meets_target(h.hash_of(l), target))
					continue;
				pool->submit(serial, nonce + (uint32_t)l, tag);
			}
		}
		nonce += (uint32_t)n;
		g_hashes.fetch_add((uint64_t)n, std::memory_order_relaxed);
	}
}

// One line for the pool connection's state. The client's retry note counts down every second
// ("… — retry in 7s"); the countdown is cut so the line only changes when the state does.
static std::string pool_line(const stratum::Client &pool)
{
	const stratum::State st = pool.state();
	std::string note = pool.status_text();
	const size_t cut = note.find(" \xE2\x80\x94 retry in");
	if (cut != std::string::npos)
		note = note.substr(0, cut) + ", retrying";
	if (st == stratum::State::Ready)
		return "pool: mining";
	if (st == stratum::State::Failed)
		return "pool error: " + (note.empty() ? std::string("connection failed") : note);
	if (note.empty()) {
		const std::string err = pool.last_error();
		return err.empty() ? "pool: connecting" : "pool error: " + err + ", retrying";
	}
	return "pool: " + note;
}

static int usage(int code)
{
	fprintf(code ? stderr : stdout,
	        "usage: vh22-headless --host HOST [--port 3956] --user ADDRESS[.WORKER] [--pass x]\n"
	        "                     [--threads N] [--lanes 96] [--interval SECONDS] [--qos default|interactive]\n"
	        "Mines VerusHash 2.2 / 2.3 (the pool's job decides) and prints a status line every interval.\n");
	return code;
}

int main(int argc, char **argv)
{
	stratum::Config cfg;
	int threads = 1, lanes = 96;
	double interval = 5.0;
	bool interactive_qos = false;
	for (int i = 1; i < argc; ++i) {
		const std::string a = argv[i];
		const bool has = i + 1 < argc;
		if (a == "--host" && has)
			cfg.host = argv[++i];
		else if (a == "--port" && has)
			cfg.port = argv[++i];
		else if (a == "--user" && has)
			cfg.user = argv[++i];
		else if (a == "--pass" && has)
			cfg.pass = argv[++i];
		else if (a == "--threads" && has)
			threads = atoi(argv[++i]);
		else if (a == "--lanes" && has)
			lanes = atoi(argv[++i]);
		else if (a == "--interval" && has)
			interval = atof(argv[++i]);
		else if (a == "--qos" && has)
			interactive_qos = !strcmp(argv[++i], "interactive");
		else if (a == "--version" || a == "-V") {
			printf("vh22-headless (Walled Garden Hasher engine, MacDualMiner front end)\n");
			return 0;
		} else if (a == "--help" || a == "-h")
			return usage(0);
		else
			return usage(2);
	}
	if (cfg.host.empty() || cfg.user.empty())
		return usage(2);
	if (threads < 1)
		threads = 1;
	if (threads > 256)
		threads = 256;
	if (lanes < 1)
		lanes = 1;
	if (interval < 1.0)
		interval = 1.0;

	setvbuf(stdout, nullptr, _IOLBF, 0);
	signal(SIGINT, on_signal);
	signal(SIGTERM, on_signal);
	signal(SIGPIPE, SIG_IGN);

	printf("vh22-headless: Walled Garden Hasher engine (GPL-3.0-or-later), command-line front end by MacDualMiner\n");
	printf("pool %s:%s, %d thread%s, %d lanes\n", cfg.host.c_str(), cfg.port.c_str(), threads,
	       threads == 1 ? "" : "s", lanes);

	stratum::Client pool;
	pool.start(cfg);
	std::vector<std::thread> workers;
	for (int i = 0; i < threads; ++i)
		workers.emplace_back(worker, &pool, i, lanes, interactive_qos);

	std::string last_line;
	uint64_t last_hashes = 0;
	double last_time = now_s();
	double next_report = last_time + interval;
	bool hashing = false;
	while (g_running.load()) {
		usleep(100000);
		const std::string line = pool_line(pool);
		if (line != last_line) {
			printf("%s\n", line.c_str());
			last_line = line;
		}
		if (g_failed_workers.load() >= threads) {
			printf("error: could not allocate the hashing contexts (%d lanes)\n", lanes);
			break;
		}
		const double t = now_s();
		const uint64_t hashes = g_hashes.load(std::memory_order_relaxed);
		if (!hashing && hashes > last_hashes) {
			// Work has just arrived (the first job, or the first after a reconnect). Time the rate from
			// here, so the wait for the pool does not drag the next reading down.
			hashing = true;
			last_hashes = hashes;
			last_time = t;
			next_report = t + interval;
			continue;
		}
		if (t < next_report)
			continue;
		const double rate = t > last_time ? (double)(hashes - last_hashes) / (t - last_time) : 0.0;
		if (hashes == last_hashes)
			hashing = false;
		last_hashes = hashes;
		last_time = t;
		next_report = t + interval;
		const stratum::StatsView s = pool.stats();
		printf("speed: %.2f MH/s | %s | shares accepted %llu rejected %llu stale %llu | difficulty %.0f\n",
		       rate / 1e6, g_hash_v2_3.load() ? "VerusHash 2.3" : "VerusHash 2.2",
		       (unsigned long long)s.accepted, (unsigned long long)s.rejected,
		       (unsigned long long)s.stale, s.difficulty);
	}

	g_running.store(false);
	for (auto &w : workers)
		w.join();
	pool.stop();
	return 0;
}
