#!/usr/bin/env python3
"""Validate fixture launch/authentication without a server, provider, or large corpus."""
import ast
import io
import json
from pathlib import Path
from types import SimpleNamespace
import unittest
import urllib.request

SCRIPTS = ('test_linux_serve_memory.py', 'test_linux_serve_rpc_pipes.py')


def fixture_namespace(script):
    source = Path(__file__).with_name(script).read_text()
    tree = ast.parse(source)
    launches = []
    namespace = {
        'binary': Path('/fixture/CodexBarCLI'), 'port': 12345,
        'home': Path('/fixture/home'), 'config': Path('/fixture/config.json'),
        'stub': Path('/fixture/codex'), 'log': None,
        'subprocess': SimpleNamespace(Popen=lambda *args, **kwargs: launches.append((args, kwargs))),
    }
    # Execute only the real fixture environment and launch expressions. Do not run
    # corpus setup, bind sockets, create subprocesses, or inspect the caller's home.
    assignments = [node for node in ast.walk(tree) if isinstance(node, ast.Assign)]
    environment = [node for node in assignments
                   if any(isinstance(target, ast.Name) and target.id == 'environment'
                          for target in node.targets)]
    launch = [node for node in assignments
              if isinstance(node.value, ast.Call)
              and isinstance(node.value.func, ast.Attribute)
              and isinstance(node.value.func.value, ast.Name)
              and node.value.func.value.id == 'subprocess' and node.value.func.attr == 'Popen']
    if len(environment) != 1 or len(launch) != 1:
        raise AssertionError('expected exactly one fixture environment and server launch')
    exec(compile(ast.Module(body=environment + launch, type_ignores=[]), script, 'exec'), namespace)
    return tree, namespace, launches[0]


class LinuxServeFixtureTests(unittest.TestCase):
    def test_servers_bind_explicit_loopback(self):
        for script in SCRIPTS:
            with self.subTest(script=script):
                _, _, (args, _) = fixture_namespace(script)
                command = args[0]
                self.assertIn('--host', command)
                self.assertEqual(command[command.index('--host') + 1], '127.0.0.1')

    def test_servers_receive_an_isolated_synthetic_token(self):
        for script in SCRIPTS:
            with self.subTest(script=script):
                _, _, (_, kwargs) = fixture_namespace(script)
                environment = kwargs['env']
                token = environment.get('AGENTBAR_SERVE_TOKEN')
                self.assertIsInstance(token, str)
                self.assertGreaterEqual(len(token), 32)
                self.assertEqual(environment['HOME'], '/fixture/home')

    def test_data_requests_authenticate_with_the_fixture_token(self):
        for script in SCRIPTS:
            with self.subTest(script=script):
                tree, namespace, (_, kwargs) = fixture_namespace(script)
                requests = []

                def urlopen(request, **options):
                    requests.append(request)
                    response = io.BytesIO(b'{}')
                    response.status = 200
                    return response

                namespace.update(json=json, urllib=SimpleNamespace(request=SimpleNamespace(
                    Request=urllib.request.Request, urlopen=urlopen)))
                getters = [node for node in ast.walk(tree)
                           if isinstance(node, ast.FunctionDef) and node.name == 'get']
                self.assertEqual(len(getters), 1)
                exec(compile(ast.Module(body=getters, type_ignores=[]), script, 'exec'), namespace)
                namespace['get']('/usage?provider=codex')
                self.assertEqual(len(requests), 1)
                self.assertIsInstance(requests[0], urllib.request.Request)
                self.assertEqual(requests[0].get_header('Authorization'),
                                 'Bearer ' + kwargs['env']['AGENTBAR_SERVE_TOKEN'])


if __name__ == '__main__':
    unittest.main()
