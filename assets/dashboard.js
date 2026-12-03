// JavaScript functions to handle actions
function connect() {
    // Implement connect logic here
    console.log('Connect action triggered');
    fetch('/connect', {
        method: 'POST',
        headers: {
            'Content-Type': 'application/json'
        }
    })
    .then(response => response.json())
    .then(data => console.log(data))
    .catch(error => console.error('Error:', error));
}

function list() {
    // Implement list logic here
    console.log('List action triggered');
    fetch('/list', {
        method: 'GET',
        headers: {
            'Content-Type': 'application/json'
        }
    })
    .then(response => response.json())
    .then(data => console.log(data))
    .catch(error => console.error('Error:', error));
}

function zap() {
    // Implement zap logic here
    console.log('Zap action triggered');
    fetch('/zap', {
        method: 'POST',
        headers: {
            'Content-Type': 'application/json'
        }
    })
    .then(response => response.json())
    .then(data => console.log(data))
    .catch(error => console.error('Error:', error));
}

function mutualZap() {
    // Implement mutual zap logic here
    console.log('Mutual Zap action triggered');
    fetch('/mutual-zap', {
        method: 'POST',
        headers: {
            'Content-Type': 'application/json'
        }
    })
    .then(response => response.json())
    .then(data => console.log(data))
    .catch(error => console.error('Error:', error));
}

function handleEndpointClick(endpoint) {
    // Implement endpoint click logic here
    console.log(`Endpoint ${endpoint} clicked`);
    fetch(`/${endpoint}`, {
        method: 'GET',
        headers: {
            'Content-Type': 'application/json'
        }
    })
    .then(response => response.json())
    .then(data => console.log(data))
    .catch(error => console.error('Error:', error));
}