// An assignment and a cancellation can cross on the server. Confirm our arrival is visible
// before looking for a cancellation in flight. No build or test runs until then.
const {setTimeout: pause} = require('node:timers/promises')
const {GITHUB_API_URL, GITHUB_REPOSITORY, GITHUB_RUN_ID: id, GITHUB_RUN_ATTEMPT: attempt, GH_TOKEN} = process.env

async function read(path) {
  const url = GITHUB_API_URL + '/repos/' + GITHUB_REPOSITORY + '/actions/runs' + path
  const response = await fetch(url, {
    headers: {authorization: 'Bearer ' + GH_TOKEN},
    signal: AbortSignal.timeout(10000)
  })
  if (!response.ok) throw new Error('Cannot read the queue, status ' + response.status)
  return {data: await response.json(), now: Date.parse(response.headers.get('date'))}
}

async function waitForDecision() {
  const {data, now} = await read('/' + id + '/attempts/' + attempt + '/jobs')
  // Only external attempts with a single job participate. A fresh assignment
  // has already been published before the earliest possible cancellation.
  const job = data.jobs[0]
  if (data.total_count !== 1 || job?.status !== 'in_progress') throw new Error('Assignment not visible yet')
  if (now < Date.parse(job.created_at) + 590000) return

  // The second attempt's completion is what started the third attempt.
  const owner = attempt === '3' ? 'completed 2' : 'requested 1'
  const title = 'Recover ' + id + ' (' + owner + ')'
  for (let page = 1; ; page++) {
    const {data} = await read('?event=workflow_run&status=in_progress&per_page=100&page=' + page)
    for (const run of data.workflow_runs) {
      if (run.path !== '.github/workflows/runner-fallback.yml') continue
      const {data: observer} = await read('/' + run.id + '/jobs')
      if (!observer.jobs.some(item => item.name === title)) continue
      console.log('Waiting for the observer of this attempt to finish.')
      while ((await read('/' + run.id)).data.status !== 'completed') await pause(3000)
      return
    }
    if (data.workflow_runs.length < 100) return
  }
}

async function start() {
  for (let tries = 1; ; tries++) {
    try {
      await waitForDecision()
      return
    } catch (error) {
      if (tries === 3) throw error
      await pause(2000)
    }
  }
}

if (require.main === module) start().catch(error => { console.error(error.message); process.exitCode = 1 })
module.exports = {waitForDecision}
