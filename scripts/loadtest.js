// Load test: a ramp from 1 to 10 users, then a 40-user burst to force load shedding.
// Run it with scripts/loadtest.sh, which also collects the cluster-side numbers.
import http from "k6/http";
import { sleep } from "k6";
import exec from "k6/execution";
import { Counter, Rate, Trend } from "k6/metrics";

const URL = __ENV.URL || "http://localhost:8080";
const KEY = __ENV.API_KEY || "";

const answered = new Counter("chat_answered");
const rejected = new Rate("chat_rejected"); // 429, the queue was full
const failed = new Rate("chat_failed"); // anything else that gave no answer
const tokens = new Counter("chat_tokens");
const duration = new Trend("chat_seconds");

const scenarios = {
  ramp: {
    executor: "ramping-vus",
    startVUs: 1,
    stages: [
      { duration: "1m", target: 1 },
      { duration: "1m", target: 5 },
      { duration: "1m", target: 5 },
      { duration: "1m", target: 10 },
      { duration: "2m", target: 10 },
    ],
    gracefulRampDown: "30s",
  },
  burst: {
    executor: "constant-vus",
    vus: 40,
    duration: "1m",
    startTime: "6m45s",
  },
};

// A threshold per scenario makes k6 report each one separately.
const thresholds = {};
for (const name of Object.keys(scenarios)) {
  for (const metric of ["chat_answered", "chat_tokens"]) {
    thresholds[`${metric}{scenario:${name}}`] = ["count>=0"];
  }
  for (const metric of ["chat_rejected", "chat_failed"]) {
    thresholds[`${metric}{scenario:${name}}`] = ["rate>=0"];
  }
  thresholds[`chat_seconds{scenario:${name}}`] = ["max>=0"];
}

export const options = { scenarios, thresholds, summaryTrendStats: ["med", "p(95)", "max"] };

const TOPICS = ["a Pod", "a Service", "an Ingress", "a ConfigMap", "a Deployment", "a Node"];

export default function () {
  const topic = TOPICS[exec.scenario.iterationInTest % TOPICS.length];
  const response = http.post(
    `${URL}/api/chat`,
    JSON.stringify({
      messages: [{ role: "user", content: `In two sentences, what is ${topic} in Kubernetes?` }],
    }),
    { headers: { "Content-Type": "application/json", "X-API-Key": KEY }, timeout: "180s" },
  );

  const busy = response.status === 429;
  const done = response.status === 200 && /event: done\ndata: (\{.*\})/.exec(response.body);
  rejected.add(busy);
  failed.add(!busy && !done);

  if (done) {
    const summary = JSON.parse(done[1]);
    answered.add(1);
    tokens.add(summary.tokens);
    duration.add(summary.duration_s);
    sleep(1);
  } else {
    // Back off as a polite client would.
    sleep(Number(response.headers["Retry-After"]) || 5);
  }
}
